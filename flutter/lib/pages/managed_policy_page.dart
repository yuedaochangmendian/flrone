import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';

/// The managed-policy editor: the switches the managed pipeline reads.
///
/// Go owns `managed_config.json`; this page reads it with its revision and
/// writes it back under that revision. Enabling the pipeline makes the build
/// emit the managed template's dns/route instead of the per-setting generators;
/// the node and subscription outbounds are untouched.
class ManagedPolicyPage extends ConsumerStatefulWidget {
  const ManagedPolicyPage({super.key});

  @override
  ConsumerState<ManagedPolicyPage> createState() => _ManagedPolicyPageState();
}

class _ManagedPolicyPageState extends ConsumerState<ManagedPolicyPage> {
  Json _managed = <String, dynamic>{};
  int _version = 0;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _error;
  int _generation = 0;

  /// The policy switches the bundled template understands. A switch absent from
  /// the document reads as off; the kernel ignores keys it does not know.
  static const _switches = <(String, String)>[
    ('regionGroups', 'Generate region groups'),
    ('adblock', 'Ad blocking'),
    ('ipv6Prefer', 'Prefer IPv6 nodes'),
    ('blockQuic', 'Block QUIC traffic'),
  ];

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
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    setState(() {
      _saving = true;
      _error = null;
    });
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
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _managed['enabled'] == true;
    final options = _options;
    return BoxPage(
      title: 'Managed policy',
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
              isLoading: _saving,
              onPressed: _saving ? null : _save,
            )
          : null,
      children: [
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
            for (final (key, label) in _switches)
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
      ],
    );
  }
}
