import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';

/// The managed policy as inline sections, so a host page can show the config
/// items directly instead of hiding them behind another entry.
///
/// Go owns `managed_config.json`; this widget reads it with its revision and
/// writes it back under that revision. The managed template is the default
/// surface: turning the pipeline off opts back into the per-setting generators.
class ManagedPolicySections extends ConsumerStatefulWidget {
  const ManagedPolicySections({super.key, this.onStateChanged});

  /// Reports the load/save state so a host page can put Reload/Save in its own
  /// toolbar. A null callback means the widget renders its own action rows.
  final void Function(ManagedPolicyState state)? onStateChanged;

  @override
  ConsumerState<ManagedPolicySections> createState() =>
      _ManagedPolicySectionsState();
}

/// The editor state a host toolbar needs to drive Reload and Save.
class ManagedPolicyState {
  const ManagedPolicyState({
    required this.loading,
    required this.saving,
    required this.dirty,
    required this.reload,
    required this.save,
  });

  final bool loading;
  final bool saving;
  final bool dirty;
  final Future<void> Function({bool confirmDiscard}) reload;
  final Future<void> Function() save;
}

class _ManagedPolicySectionsState extends ConsumerState<ManagedPolicySections> {
  Json _managed = <String, dynamic>{};
  int _version = 0;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _error;
  int _generation = 0;

  static const switches = <(String, String)>[
    ('regionGroups', 'Generate region groups'),
    ('adblock', 'Ad blocking'),
    ('ipv6Prefer', 'Prefer IPv6 nodes'),
    ('blockQuic', 'Block QUIC traffic'),
  ];

  static const ruleSetTags = <String>[
    'ads',
    'private',
    'applications',
    'microsoft-cn',
    'apple-cn',
    'google-cn',
    'games-cn',
    'games',
    'ai',
    'networktest',
    'proxy',
    'cn',
    'cnip',
    'telegramip',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _load();
      _report();
    });
  }

  void _report() {
    final callback = widget.onStateChanged;
    if (callback == null || !mounted) return;
    callback(
      ManagedPolicyState(
        loading: _loading,
        saving: _saving,
        dirty: _dirty,
        reload: _load,
        save: _save,
      ),
    );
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
    _report();
    try {
      final snapshot = await ref
          .read(boxControllerProvider)
          .managedConfigSnapshot();
      if (!mounted || generation != _generation) return;
      setState(() {
        _managed = snapshot.managed;
        _version = snapshot.version;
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
    _report();
  }

  List<String> get _regions {
    final raw = _managed['regions'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is String) item,
    ];
  }

  bool _regionEnabled(String tag) {
    final regions = _regions;
    return regions.isEmpty || regions.contains(tag);
  }

  Json get _options {
    final raw = _managed['options'];
    return raw is Map
        ? Json.from(raw.cast<String, dynamic>())
        : <String, dynamic>{};
  }

  void _edit(void Function(Json managed) mutate) {
    setState(() {
      mutate(_managed);
      _dirty = true;
    });
    _report();
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    _report();
    try {
      final result = await ref
          .read(boxControllerProvider)
          .managedConfigSave(_managed, baseVersion: _version);
      if (!mounted) return;
      setState(() {
        _managed = result.managed;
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
    _report();
  }

  /// The sections a host page appends to its own children.
  List<Widget> sections(BuildContext context) {
    final enabled = _managed['enabled'] != false;
    final options = _options;
    return [
      if (_error != null)
        generateSection(items: [ListItem(title: Text(_error!))]),
      generateSection(
        title: context.tr('Managed pipeline'),
        items: [
          ListItem.toggle(
            title: Text(context.tr('Generate DNS and routing')),
            subtitle: Text(
              context.tr(
                'The managed template replaces the DNS and route sections.',
              ),
            ),
            value: enabled,
            onChanged: _loading
                ? null
                : (value) => _edit((managed) => managed['enabled'] = value),
          ),
        ],
        footer: context.tr(
          'Nodes and subscriptions keep their own outbounds either way.',
        ),
      ),
      generateSection(
        title: context.tr('Policy switches'),
        items: [
          for (final (key, label) in switches)
            ListItem.toggle(
              title: Text(context.tr(label)),
              value: options[key] == true,
              onChanged: _loading || !enabled
                  ? null
                  : (value) => _edit((managed) {
                      final next = Map<String, dynamic>.from(_options);
                      next[key] = value;
                      managed['options'] = next;
                    }),
            ),
        ],
        footer: context.tr(
          'Switches apply to the managed template on the next build.',
        ),
      ),
      generateSection(
        title: context.tr('Rule sets'),
        items: [
          for (final tag in ruleSetTags)
            ListItem.toggle(
              title: Text(tag),
              value: _regionEnabled(tag),
              onChanged: _loading || !enabled
                  ? null
                  : (value) => _edit((managed) {
                      final current = _regions.isEmpty ? ruleSetTags : _regions;
                      final next = <String>[
                        for (final item in current)
                          if (item != tag) item,
                      ];
                      if (value) next.add(tag);
                      if (next.length == ruleSetTags.length) {
                        managed.remove('regions');
                      } else {
                        managed['regions'] = next;
                      }
                    }),
            ),
        ],
        footer: context.tr('All sets are used until you narrow the selection.'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => Column(children: sections(context));
}
