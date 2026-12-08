import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';

/// The managed policy as the routing table itself.
///
/// The page is one switch and the rule list: tapping a rule chooses the outbound
/// that rule uses. Go owns `managed_config.json`; this widget reads it with its
/// revision and writes the choices back under that revision.
class ManagedPolicySections extends ConsumerStatefulWidget {
  const ManagedPolicySections({super.key, this.onStateChanged});

  /// Reports the load/save state so the host page can put Reload/Save in its own
  /// toolbar.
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
  List<ManagedRouteRule> _rules = const [];
  int _version = 0;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _error;
  int _generation = 0;

  /// The outbounds a rule may be pointed at. `reject` blocks the traffic instead
  /// of routing it; the kernel turns that into a reject action on the rule.
  static const _targets = <String>['proxy', 'direct', 'reject'];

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
        _rules = snapshot.rules;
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

  Json get _choices {
    final raw = _managed['routeOutbounds'];
    return raw is Map
        ? Json.from(raw.cast<String, dynamic>())
        : <String, dynamic>{};
  }

  /// The outbound in effect for one row: the saved choice, else the template's.
  String _effective(ManagedRouteRule rule) {
    final saved = _choices[rule.key];
    if (saved is String && saved.isNotEmpty) return saved;
    return rule.outbound;
  }

  /// A pipeline step (sniff / hijack-dns / resolve) has no outbound, so it gets
  /// no subtitle rather than a misleading one.
  String? _rowSubtitle(ManagedRouteRule rule) =>
      rule.editable ? _targetLabel(_effective(rule)) : null;

  Future<void> _choose(ManagedRouteRule rule) async {
    final picked = await openPage<String>(
      context,
      _OutboundPickerPage(
        title: rule.label,
        targets: _targets,
        selected: _effective(rule),
        label: _targetLabel,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      final next = Map<String, dynamic>.from(_choices);
      // Choosing the template's own outbound clears the override, so the
      // document only carries real departures from the bundled table.
      if (picked == rule.outbound) {
        next.remove(rule.key);
      } else {
        next[rule.key] = picked;
      }
      if (next.isEmpty) {
        _managed.remove('routeOutbounds');
      } else {
        _managed['routeOutbounds'] = next;
      }
      _dirty = true;
    });
    _report();
  }

  static String _targetLabel(String target) => switch (target) {
    'proxy' => 'Proxy',
    'direct' => 'Direct',
    _ => 'Block',
  };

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
        _rules = result.rules;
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

  @override
  Widget build(BuildContext context) {
    final enabled = _managed['enabled'] != false;
    return Column(
      children: [
        if (_error != null)
          generateSection(items: [ListItem(title: Text(_error!))]),
        generateSection(
          title: context.tr('Managed pipeline'),
          items: [
            ListItem.toggle(
              title: Text(context.tr('Generate DNS and routing')),
              value: enabled,
              onChanged: _loading
                  ? null
                  : (value) {
                      setState(() {
                        _managed['enabled'] = value;
                        _dirty = true;
                      });
                      _report();
                    },
            ),
          ],
        ),
        generateSection(
          title: context.tr('Routing rules'),
          items: [
            for (final rule in _rules)
              ListItem(
                title: Text(rule.label),
                subtitle: switch (_rowSubtitle(rule)) {
                  final String text => Text(context.tr(text)),
                  null => null,
                },
                // A pipeline step (sniff / hijack / resolve) has no outbound to
                // choose, so its row is not tappable.
                onTap: _loading || !enabled || !rule.editable
                    ? null
                    : () => _choose(rule),
              ),
          ],
          footer: context.tr('Tap a rule to choose the outbound it uses.'),
        ),
      ],
    );
  }
}

/// The outbound chooser: one row per target, the current one checked.
class _OutboundPickerPage extends StatelessWidget {
  const _OutboundPickerPage({
    required this.title,
    required this.targets,
    required this.selected,
    required this.label,
  });

  final String title;
  final List<String> targets;
  final String selected;
  final String Function(String) label;

  @override
  Widget build(BuildContext context) => BoxPage(
    title: title,
    children: [
      generateSection(
        items: [
          for (final target in targets)
            ListItem(
              title: Text(context.tr(label(target))),
              trailing: target == selected
                  ? const GlyphIcon(AppGlyphs.check)
                  : null,
              onTap: () => Navigator.pop(context, target),
            ),
        ],
      ),
    ],
  );
}
