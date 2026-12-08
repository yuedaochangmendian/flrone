// The Routing screen, aligned to Throne's `RouteFragment`: the main screen is the
// list of routing tables, not one table's rules. Each card shows the name, the
// active mark and a summary; tapping it makes it current, the edit icon opens the
// rule editor, and the options menu renames / clones / deletes it.
//
// Throne's toolbar also offers import / scan / download / update-all / tester /
// repository / IP lists. None has a host action here, so they are absent rather
// than drawn dead.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';
import 'route_engine_settings_page.dart';
import 'route_object_page.dart';

export 'route_engine_settings_page.dart'
    show RouteEngineSettingsPage, routeDateTime;

class RoutingPage extends ConsumerStatefulWidget {
  const RoutingPage({super.key});

  @override
  ConsumerState<RoutingPage> createState() => _RoutingPageState();
}

class _RoutingPageState extends ConsumerState<RoutingPage> {
  RouteProfileList? _list;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final list = await ref.read(boxControllerProvider).routeProfiles();
      if (!mounted) return;
      setState(() {
        _list = list;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = BoxController.describe(error));
    }
  }

  /// Runs one mutation with the list disabled, then reloads. A failure is
  /// reported through the controller so it reaches the banner like every other
  /// API error.
  Future<void> _mutate(Future<void> Function(BoxController box) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    final box = ref.read(boxControllerProvider);
    try {
      await action(box);
      await _load();
    } catch (error) {
      box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _select(RouteProfile profile) async {
    final list = _list;
    if (list == null || profile.id == list.current) return;
    await _mutate((box) => box.setSetting('currentRouteId', profile.id));
  }

  Future<String?> _askName({required String title, String initial = ''}) =>
      showAppDialog<String>(
        context,
        child: InputDialog(
          title: context.tr(title),
          value: initial,
          hintText: context.tr('Name'),
        ),
      );

  Future<void> _create() async {
    final name = await _askName(title: 'New routing table');
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _mutate((box) => box.routeProfileSave(name: name.trim()));
  }

  /// Creates a table from a bundled preset. The host lists the assets, the
  /// kernel seeds the rules and derives a provider per referenced tag, so the
  /// rule-set mirror applies exactly as it does for the default table.
  Future<void> _createFromPreset() async {
    if (_busy) return;
    final box = ref.read(boxControllerProvider);
    final List<RoutePreset> presets;
    try {
      presets = await box.routePresets();
    } catch (error) {
      box.report(error);
      return;
    }
    if (!mounted) return;
    if (presets.isEmpty) {
      showAppBanner(context, context.tr('No bundled preset'));
      return;
    }
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('New from preset'),
      options: [for (final preset in presets) (preset.name, preset.label)],
    );
    if (picked == null || !mounted) return;
    final preset = presets.firstWhere((p) => p.name == picked);
    final name = await _askName(
      title: 'New from preset',
      initial: preset.label,
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _mutate(
      (box) => box.routeProfileSave(name: name.trim(), rules: preset.rules),
    );
  }

  Future<void> _rename(RouteProfile profile) async {
    final name = await _askName(title: 'Rename', initial: profile.name);
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _mutate(
      (box) => box.routeProfileSave(id: profile.id, name: name.trim()),
    );
  }

  /// Clone reads the source table's rules and writes them into a new one. The
  /// host has no clone action, and inventing one would duplicate the revision
  /// guard the save path already carries.
  Future<void> _clone(RouteProfile profile) async {
    final name = await _askName(
      title: 'Clone',
      initial: '${profile.name} copy',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final list = _list;
    if (list == null) return;
    // The editor reads the current table, so switch to the source first.
    await _mutate((box) async {
      final originalCurrent = list.current;
      if (profile.id != originalCurrent) {
        await box.setSetting('currentRouteId', profile.id);
      }
      final source = await box.routeObjectSnapshot();
      final id = await box.routeProfileSave(name: name.trim());
      try {
        await box.setSetting('currentRouteId', id);
        final created = await box.routeObjectSnapshot();
        await box.routeObjectSave(source.route, baseVersion: created.version);
      } catch (_) {
        // The table exists but its rules were never written. Leaving it would
        // strand an empty table the user did not ask for, so drop it and put the
        // selection back. A rollback failure must not mask the original error.
        try {
          await box.setSetting('currentRouteId', originalCurrent);
          await box.routeProfileDelete(id);
        } catch (rollback) {
          box.report(rollback);
        }
        rethrow;
      }
    });
  }

  Future<void> _delete(RouteProfile profile) async {
    final list = _list;
    if (list != null && list.profiles.length <= 1) {
      showAppBanner(
        context,
        context.tr('The last routing table cannot be deleted'),
      );
      return;
    }
    if (!await confirm(
      context,
      'Delete this routing table?',
      action: 'Delete',
    )) {
      return;
    }
    await _mutate((box) => box.routeProfileDelete(profile.id));
  }

  Future<void> _options(RouteProfile profile) async {
    final picked = await showOptionSheet<String>(
      context: context,
      title: profile.name,
      options: [
        ('rename', context.tr('Rename')),
        ('clone', context.tr('Clone')),
        ('delete', context.tr('Delete')),
      ],
    );
    if (!mounted || picked == null) return;
    switch (picked) {
      case 'rename':
        await _rename(profile);
      case 'clone':
        await _clone(profile);
      case 'delete':
        await _delete(profile);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return BoxPage(
      title: 'Routing',
      loading: list == null && _error == null,
      error: _error,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.add,
          tooltip: context.tr('New routing table'),
          onPressed: _busy ? null : _create,
        ),
        IconButtonData(
          glyph: AppGlyphs.importFile,
          tooltip: context.tr('New from preset'),
          onPressed: _busy ? null : _createFromPreset,
        ),
        IconButtonData(
          glyph: AppGlyphs.settings,
          tooltip: context.tr('Routing settings'),
          onPressed: () => openPage(context, const RouteEngineSettingsPage()),
        ),
      ],
      children: [
        if (list != null)
          generateSection(
            title: context.tr('Routing tables'),
            items: [
              for (final profile in list.profiles)
                ListItem(
                  title: Text(profile.name),
                  subtitle: Text(
                    '${profile.rules} ${context.tr('rules')} · '
                    '${profile.ruleSets} ${context.tr('rule sets')}',
                  ),
                  leading: profile.id == list.current
                      ? const GlyphIcon(AppGlyphs.check)
                      : const GlyphIcon(AppGlyphs.rules),
                  trailing: IconButton(
                    icon: const GlyphIcon(AppGlyphs.more),
                    tooltip: context.tr('More'),
                    onPressed: _busy ? null : () => _options(profile),
                  ),
                  onTap: _busy ? null : () => _select(profile),
                ),
            ],
            footer: context.tr(
              'The active table is what the next build routes with.',
            ),
          ),
        if (list != null)
          generateSection(
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.edit),
                title: Text(context.tr('Edit rules')),
                subtitle: Text(
                  context.tr('Rules, rule sets and the final outbound'),
                ),
                trailing: const GlyphIcon(AppGlyphs.chevronForward),
                onTap: () => openPage(context, const RouteObjectPage()),
              ),
            ],
          ),
      ],
    );
  }
}
