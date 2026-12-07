// The DNS surface as the kernel schema states it.
//
// The page does not hard-code field lists: it reads `$defs.DNS` (the option
// keys), `$defs.DNSServer` (one variant per server type, with that type's own
// fields), `$defs.DNSRule` (the match conditions) and `$defs.DNSRuleAction` (one
// variant per action) out of the bundled schema asset — the same document the
// JSON editor and the protocol forms validate against, regenerated from the
// MiChongs xiaoba kernel. A kernel update therefore reaches the DNS UI by
// replacing the asset, and test/dns_document_test.dart pins the key sets the
// plain-Dart model spells out.

import '../ui/json/engine/schema_document.dart';
import '../ui/json/engine/schema_store.dart';

/// What control a field takes.
enum DnsFieldKind { boolean, integer, duration, text, list, object }

/// One editable key of a schema object.
class DnsField {
  const DnsField(
    this.key,
    this.kind, {
    this.choices = const <String>[],
    this.required = false,
  });

  final String key;
  final DnsFieldKind kind;

  /// The enum values of a [DnsFieldKind.list] field, or the alternatives of a
  /// free-form text field (empty when the field takes anything).
  final List<String> choices;
  final bool required;

  /// Whether the value is an object edited as JSON rather than as a row.
  bool get nested => kind == DnsFieldKind.object && choices.isEmpty;

  /// A short hint for the dialog of a nested field.
  String get hint => switch (kind) {
    DnsFieldKind.boolean => 'true or false',
    DnsFieldKind.integer => 'A whole number',
    DnsFieldKind.duration => 'A duration: 2s, 500ms, 1m30s',
    DnsFieldKind.list => 'One value per line',
    _ => 'JSON object',
  };
}

/// One schema union variant: its type/action constant and its own fields.
class DnsVariant {
  const DnsVariant(this.name, this.fields);

  final String name;
  final List<DnsField> fields;
}

/// The DNS definitions of one schema document.
class DnsSchema {
  DnsSchema._({
    required this.options,
    required this.serverTypes,
    required this.ruleFilters,
    required this.ruleActions,
  });

  /// The `dns` option keys, minus `servers`/`rules` and the optimistic pair the
  /// page renders as its own section.
  final List<DnsField> options;

  /// One variant per `dns.servers` type, in schema order.
  final List<DnsVariant> serverTypes;

  /// The `dns.rules` match conditions, in schema order.
  final List<DnsField> ruleFilters;

  /// One variant per `dns.rules[].action` value, in schema order.
  final List<DnsVariant> ruleActions;

  /// Loads the bundled asset (the editor's own schema store) and derives the
  /// DNS surface. Null when the asset is missing or is not a schema.
  static Future<DnsSchema?> load() async {
    final document = await SchemaStore.get();
    if (document == null) return null;
    return fromDocument(document);
  }

  static DnsSchema? fromDocument(SchemaDocument document) {
    final defs = SchemaDocument.obj(document.root[r'$defs']);
    if (defs == null) return null;
    final dns = SchemaDocument.obj(defs['DNS']);
    final server = SchemaDocument.obj(defs['DNSServer']);
    final rule = SchemaDocument.obj(defs['DNSRule']);
    final action = SchemaDocument.obj(defs['DNSRuleAction']);
    if (dns == null || server == null || rule == null || action == null) {
      return null;
    }
    final resolver = _Resolver(defs);
    return DnsSchema._(
      options: <DnsField>[
        for (final entry
            in (SchemaDocument.obj(dns['properties']) ??
                    const <String, dynamic>{})
                .entries)
          if (!const <String>{
            'servers',
            'rules',
            'optimistic',
          }.contains(entry.key))
            resolver.field(entry.key, entry.value),
      ],
      serverTypes: resolver.variants(server, 'type'),
      ruleFilters: resolver.filters(rule),
      ruleActions: resolver.variants(action, 'action'),
    );
  }
}

/// Reads schema nodes into [DnsField]s, following `$ref` into `$defs`.
class _Resolver {
  _Resolver(this.defs);

  final Map<String, dynamic> defs;

  /// A node's definition, following `$ref` chains.
  Map<String, dynamic> deref(Object? node, [int depth = 0]) {
    final object = SchemaDocument.obj(node);
    if (object == null || depth > 8) return const <String, dynamic>{};
    final ref = object[r'$ref'];
    if (ref is String && ref.startsWith(r'#/$defs/')) {
      final name = ref.substring(r'#/$defs/'.length).split('/').last;
      return deref(defs[name], depth + 1);
    }
    return object;
  }

  String? refName(Object? node) {
    final object = SchemaDocument.obj(node);
    final ref = object?[r'$ref'];
    if (ref is! String) return null;
    return ref.split('/').last;
  }

  /// Every `enum` a node (or its `$ref`, or its anyOf branches) carries.
  List<String> choices(Object? node, [int depth = 0]) {
    if (depth > 4) return const <String>[];
    final object = SchemaDocument.obj(node);
    if (object == null) return const <String>[];
    final direct = object['enum'];
    if (direct is List) {
      return <String>[
        for (final value in direct)
          if (value is String) value,
      ];
    }
    final ref = object[r'$ref'];
    if (ref is String) {
      final name = ref.split('/').last;
      return choices(defs[name], depth + 1);
    }
    final found = <String>[];
    for (final key in const <String>['anyOf', 'oneOf']) {
      for (final branch in SchemaDocument.list(object[key])) {
        for (final value in choices(branch, depth + 1)) {
          if (!found.contains(value)) found.add(value);
        }
      }
    }
    return found;
  }

  DnsField field(String key, Object? node, {bool required = false}) {
    final name = refName(node);
    final object = deref(node);
    final type = object['type'];
    final values = choices(node);
    if (name == 'Duration') {
      return DnsField(key, DnsFieldKind.duration, required: required);
    }
    if (type == 'boolean') {
      return DnsField(key, DnsFieldKind.boolean, required: required);
    }
    if (type == 'integer' || type == 'number') {
      return DnsField(key, DnsFieldKind.integer, required: required);
    }
    if (type == 'array' || _hasBranch(node, 'array')) {
      final items = object['items'];
      return DnsField(
        key,
        DnsFieldKind.list,
        choices: items == null ? values : choices(items),
        required: required,
      );
    }
    if (values.isNotEmpty) {
      return DnsField(
        key,
        DnsFieldKind.text,
        choices: values,
        required: required,
      );
    }
    if (type == 'object' || type == 'string' || type == null) {
      if (type == 'string' && !_hasBranch(node, 'object')) {
        return DnsField(key, DnsFieldKind.text, required: required);
      }
      return DnsField(key, DnsFieldKind.object, required: required);
    }
    return DnsField(key, DnsFieldKind.text, required: required);
  }

  /// Whether any `$ref`/anyOf branch of [node] has [type].
  bool _hasBranch(Object? node, String type) {
    final object = SchemaDocument.obj(node);
    if (object == null) return false;
    if (object['type'] == type) return true;
    final ref = object[r'$ref'];
    if (ref is String) return _hasBranch(defs[ref.split('/').last], type);
    for (final key in const <String>['anyOf', 'oneOf']) {
      for (final branch in SchemaDocument.list(object[key])) {
        if (_hasBranch(branch, type)) return true;
      }
    }
    return false;
  }

  /// The variants of a union: `name` is the const property naming each branch.
  List<DnsVariant> variants(Map<String, dynamic> union, String name) {
    final variants = <DnsVariant>[];
    for (final branch in SchemaDocument.list(union['oneOf'])) {
      final object = SchemaDocument.obj(branch);
      if (object == null) continue;
      final properties =
          SchemaDocument.obj(object['properties']) ?? const <String, dynamic>{};
      final constant = SchemaDocument.obj(properties[name])?['const'];
      final required = <String>{
        for (final key in SchemaDocument.list(object['required']))
          if (key is String) key,
      };
      final fields = <DnsField>[
        for (final entry in properties.entries)
          if (entry.key != name && entry.key != 'tag')
            field(
              entry.key,
              entry.value,
              required: required.contains(entry.key),
            ),
      ];
      variants.add(DnsVariant(constant is String ? constant : '?', fields));
    }
    return variants;
  }

  /// The match conditions of `$defs.DNSRule`: every branch's own properties plus
  /// its `allOf` parts (the union builds each variant from a shared match object),
  /// minus the metadata keys the rule editor owns.
  List<DnsField> filters(Map<String, dynamic> rule) {
    const skip = <String>{'type', 'action'};
    final seen = <String>{};
    final fields = <DnsField>[];
    void add(Map<String, dynamic> properties, Set<String> required) {
      for (final entry in properties.entries) {
        if (skip.contains(entry.key) || !seen.add(entry.key)) continue;
        fields.add(
          field(entry.key, entry.value, required: required.contains(entry.key)),
        );
      }
    }

    for (final branch in SchemaDocument.list(rule['oneOf'])) {
      final object = SchemaDocument.obj(branch);
      if (object == null) continue;
      final required = <String>{
        for (final key in SchemaDocument.list(object['required']))
          if (key is String) key,
      };
      add(
        SchemaDocument.obj(object['properties']) ?? const <String, dynamic>{},
        required,
      );
      for (final part in SchemaDocument.list(object['allOf'])) {
        final partObject = SchemaDocument.obj(part);
        if (partObject == null) continue;
        final partRequired = <String>{
          for (final key in SchemaDocument.list(partObject['required']))
            if (key is String) key,
        };
        add(
          SchemaDocument.obj(partObject['properties']) ??
              const <String, dynamic>{},
          partRequired,
        );
      }
    }
    return fields;
  }
}
