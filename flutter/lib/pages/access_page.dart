import 'package:collection/collection.dart';
import 'package:flutter/services.dart';

import '../widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

class AccessPage extends ConsumerStatefulWidget {
  const AccessPage({super.key});
  @override
  ConsumerState<AccessPage> createState() => _AccessPageState();
}

class _AccessPageState extends ConsumerState<AccessPage> {
  /// Android package names, the same rule PackageNameInput.isPackageName enforces natively.
  static final _packageName = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)*$',
  );
  Future<List<Json>>? _apps;
  final _scroll = ScrollController();
  Json? _draft, _saved;
  List<Json>? _displaySource, _displayApps;
  Set<String>? _displaySelection;
  Set<String> _pinned = {};
  String _query = '', _sort = 'Default';
  bool _system = false,
      _nonInternet = false,
      _selectedOnly = false,
      _saving = false;

  /// The smart selection is a channel round trip plus one package-manager pass per app, so the
  /// screen treats it as busy exactly like a save (no edits land while it runs).
  bool _smart = false;
  bool get _enabled => _draft?['perAppEnabled'] == true;
  bool get _busy => _saving || _smart;
  Set<String> get _selected =>
      ((_draft?['perAppList']) as List? ?? []).cast<String>().toSet();
  bool get _hasChanges =>
      !const DeepCollectionEquality().equals(_draft, _saved);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_draft == null) {
      final settings = ref.read(boxControllerProvider).settings;
      _draft = {
        'perAppEnabled': settings['perAppEnabled'] == true,
        'perAppMode': (settings['perAppMode'] as num?)?.toInt() == 2 ? 2 : 1,
        'perAppList': List<String>.of(
          (settings['perAppList'] as List? ?? []).cast<String>(),
        ),
      };
      _saved = Map.of(_draft!);
      _pinned = _selected;
    }
    _apps ??= _load(refresh: true);
  }

  Future<List<Json>> _load({bool refresh = false}) async => rows(
    await ref.read(boxControllerProvider).appsList({
      'refresh': refresh,
      'system': _system,
      'nonInternet': _nonInternet,
    }),
  );

  void _reload() {
    ref.read(boxControllerProvider).appIcons.clear();
    final apps = _load(refresh: true);
    setState(() {
      _apps = apps;
    });
  }

  void _filter(VoidCallback change, {bool sourceChanged = false}) {
    setState(() {
      change();
      _displayApps = null;
      if (sourceChanged) _apps = _load();
    });
  }

  List<Json> _display(List<Json> source, Set<String> selected) {
    if (identical(source, _displaySource) &&
        _displayApps != null &&
        (!_selectedOnly ||
            const SetEquality<String>().equals(selected, _displaySelection))) {
      return _displayApps!;
    }
    final words = _query.toLowerCase().trim().split(RegExp(r'\s+'));
    final apps = source
        .where(
          (app) =>
              (_system || app['system'] != true) &&
              (_nonInternet || app['internet'] != false) &&
              (!_selectedOnly || selected.contains(app['package'])) &&
              words.every(
                '${app['name']} ${app['package']}'.toLowerCase().contains,
              ),
        )
        .toList();
    apps.sort((a, b) {
      final pinned =
          (_pinned.contains(b['package']) ? 1 : 0) -
          (_pinned.contains(a['package']) ? 1 : 0);
      if (pinned != 0) return pinned;
      if (_sort == 'Time') {
        final time = (b['updatedAt'] as num? ?? 0).compareTo(
          a['updatedAt'] as num? ?? 0,
        );
        if (time != 0) return time;
      }
      final aName = a['name'].toString(), bName = b['name'].toString();
      final name = _sort == 'Name'
          ? aName.compareTo(bName)
          : aName.toLowerCase().compareTo(bName.toLowerCase());
      return name != 0
          ? name
          : a['package'].toString().compareTo(b['package'].toString());
    });
    _displaySource = source;
    _displaySelection = selected;
    return _displayApps = apps;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _set(String key, dynamic value) {
    if (!_busy) setState(() => _draft![key] = value);
  }

  void _toggle(String package) {
    if (!_enabled || _busy) return;
    final next = _selected;
    next.contains(package) ? next.remove(package) : next.add(package);
    _set('perAppList', next.toList()..sort());
  }

  /// The whole row is the control, not just the checkbox, so a tap anywhere either toggles the
  /// app or says why it cannot.
  void _tapRow(String package) {
    if (_busy) return;
    if (!_enabled) {
      _hint('Access control is disabled');
      return;
    }
    _toggle(package);
  }

  void _hint(String message) => showAppBanner(context, context.tr(message));

  Future<bool> _save() async {
    if (_busy) return false;
    setState(() => _saving = true);
    final values = Map<String, dynamic>.of(_draft!);
    var saved = false;
    try {
      saved = await ref.read(boxControllerProvider).setSettings(values);
    } catch (error) {
      ref.read(boxControllerProvider).report(error);
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          if (saved) _saved = values;
        });
      }
    }
    return saved;
  }

  Future<bool> _back(BuildContext context) async {
    if (_busy) return false;
    final decision = await showAppDialog<String>(
      context,
      child: Builder(
        builder: (dialogContext) => AlertDialog(
          title: dialogContext.tr('Unsaved changes'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(dialogContext.tr('Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'discard'),
              child: Text(dialogContext.tr('Discard')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'save'),
              child: Text(dialogContext.tr('Save')),
            ),
          ],
        ),
      ),
    );
    return decision == 'discard' || decision == 'save' && await _save();
  }

  /// Bettbox's 智能选择: one tap fills the list from the host's mainland classification.
  ///
  /// The direction follows the mode — "proxy selected apps" selects everything that is *not*
  /// a mainland app, "bypass selected apps" selects exactly those — and only the rows the
  /// screen currently has loaded are considered, so the source filters still decide the
  /// universe. It writes a draft like any other edit: Save is still the commit.
  Future<void> _smartSelect() async {
    if (_busy) return;
    if (!_enabled) {
      _hint('Access control is disabled');
      return;
    }
    setState(() => _smart = true);
    try {
      final box = ref.read(boxControllerProvider);
      final classified = await box.appsChina();
      final china = {
        for (final name in (classified as List? ?? const [])) '$name',
      };
      final source = await _apps;
      final mode = _draft!['perAppMode'];
      final picked = <String>[
        for (final app in source ?? const <Json>[])
          if (mode == 2
              ? !china.contains(app['package'])
              : china.contains(app['package']))
            app['package'] as String,
      ]..sort();
      if (!mounted) return;
      // `_set` refuses edits while busy, and this method *is* the busy window, so the draft is
      // written here and the busy flag drops in the same frame.
      setState(() {
        _draft!['perAppList'] = picked;
        _smart = false;
      });
      showAppBanner(
        context,
        context
            .tr('Selected {count} apps')
            .replaceAll('{count}', '${picked.length}'),
      );
    } catch (error) {
      ref.read(boxControllerProvider).report(error);
    } finally {
      if (mounted && _smart) setState(() => _smart = false);
    }
  }

  Future<void> _import() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || !mounted) return;
    // The native clipboard contract (AppManagerActivity's import): whole lines, an optional
    // leading true/false bypass flag, the "unknown" sentinel dropped, and every remaining line
    // validated as one package name (PackageNameInput.rejectInvalid). A sentence's words are
    // refused as a whole line rather than kept as fake apps.
    final lines = text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    final first = lines.firstOrNull;
    final bool? bypass = first == 'true'
        ? true
        : first == 'false'
        ? false
        : null;
    final packages = (bypass == null ? lines : lines.skip(1))
        .where((name) => name != 'unknown')
        .toList();
    if (bypass == null && packages.isEmpty) {
      showAppBanner(context, context.tr('Failed to import.'));
      return;
    }
    final invalid = packages
        .where((name) => !_packageName.hasMatch(name))
        .take(3)
        .toList();
    if (invalid.isNotEmpty) {
      showAppBanner(
        context,
        context
            .tr('Not a valid package name: {names}')
            .replaceAll('{names}', invalid.join(', ')),
      );
      return;
    }
    if (bypass != null) _set('perAppMode', bypass ? 1 : 2);
    _set('perAppList', packages.toSet().toList()..sort());
  }

  // The "Application query" sheet is gone with the Shizuku/Root choice: the host
  // only ever queries the platform PackageManager (the schema setter is a no-op
  // and `settingsWire` forces "ROOT"), so picking Shizuku silently reverted on
  // the next read. The failure state's button now retries the load directly.

  PopupMenuItem _option(
    String label,
    String value,
    VoidCallback change, {
    bool checked = false,
    PopupMenuSection? section,
  }) => PopupMenuItem(
    label: context.tr(label),
    checked: checked,
    section: section,
    onPressed: change,
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: _apps,
    builder: (context, snapshot) {
      final selected = _selected;
      final apps = _display(snapshot.data ?? const <Json>[], selected);
      final allSelected =
          apps.isNotEmpty &&
          apps.every((app) => selected.contains(app['package']));
      final selectAll = _enabled && apps.isNotEmpty
          ? IconButtonData(
              glyph: allSelected ? AppGlyphs.deselect : AppGlyphs.selectAll,
              tooltip: context.tr(allSelected ? 'Deselect all' : 'Select all'),
              onPressed: _saving
                  ? null
                  : () {
                      final next = Set<String>.of(selected),
                          visible = apps.map((app) => app['package'] as String);
                      allSelected
                          ? next.removeAll(visible)
                          : next.addAll(visible);
                      _set('perAppList', next.toList()..sort());
                    },
            )
          : null;
      final mode = _draft!['perAppMode'];
      return PopGuard(
        onPop: _hasChanges || _saving ? _back : null,
        child: Scaffold(
          title: context.tr('Access control'),
          isLoading: _busy,
          searchInBar: true,
          searchState: AppBarSearchState(
            onSearch: (query) => _filter(() {
              _query = query;
              _pinned = _selected;
            }),
          ),
          searchActions: [?selectAll],
          iconActions: [?selectAll],
          confirmationAction: _hasChanges
              ? IconButtonData(
                  glyph: AppGlyphs.check,
                  tooltip: context.tr('Save'),
                  onPressed: _saving ? null : _save,
                )
              : null,
          menuItems: [
            PopupMenuItem(
              glyph: AppGlyphs.toggleOn,
              label: context.tr('Turn on'),
              checked: _enabled,
              section: PopupMenuSection(title: context.tr('Access control')),
              onPressed: () => _set('perAppEnabled', true),
            ),
            PopupMenuItem(
              glyph: AppGlyphs.toggle,
              label: context.tr('Turn off'),
              checked: !_enabled,
              onPressed: () => _set('perAppEnabled', false),
            ),
            PopupMenuItem(
              glyph: AppGlyphs.sliders,
              label: context.tr('Settings'),
              subtitle: context.tr(
                mode == 2 ? 'Proxy selected apps' : 'Bypass selected apps',
              ),
              section: const PopupMenuSection(),
              subItems: [
                for (final value in [2, 1])
                  _option(
                    value == 2 ? 'Proxy selected apps' : 'Bypass selected apps',
                    '$value',
                    () => _set('perAppMode', value),
                    checked: mode == value,
                    section: value == 2
                        ? PopupMenuSection(title: context.tr('Mode'))
                        : null,
                  ),
                for (final sort in ['Default', 'Name', 'Time'])
                  _option(
                    sort,
                    sort,
                    () => _filter(() => _sort = sort),
                    checked: sort == _sort,
                    section: sort == 'Default'
                        ? PopupMenuSection(title: context.tr('Sort'))
                        : null,
                  ),
                _option(
                  'Show system apps',
                  '',
                  () => _filter(() => _system = !_system, sourceChanged: true),
                  checked: _system,
                  section: PopupMenuSection(title: context.tr('Source')),
                ),
                _option(
                  'Show apps without Internet permission',
                  '',
                  () => _filter(
                    () => _nonInternet = !_nonInternet,
                    sourceChanged: true,
                  ),
                  checked: _nonInternet,
                ),
                _option(
                  'Selected apps',
                  '',
                  () => _filter(() => _selectedOnly = !_selectedOnly),
                  checked: _selectedOnly,
                ),
              ],
            ),
            PopupMenuItem(
              glyph: AppGlyphs.moreCircle,
              label: context.tr('Action'),
              subItems: [
                PopupMenuItem(
                  glyph: AppGlyphs.sparkle,
                  label: context.tr('Smart select'),
                  onPressed: _busy || !_enabled ? null : _smartSelect,
                ),
                PopupMenuItem(
                  glyph: AppGlyphs.copy,
                  label: context.tr('Clipboard export'),
                  onPressed: () => Clipboard.setData(
                    ClipboardData(
                      // The native export leads with the bypass flag (AppManagerActivity's clipboard).
                      text:
                          '${mode == 1 ? 'true' : 'false'}\n${selected.join('\n')}',
                    ),
                  ),
                ),
                PopupMenuItem(
                  glyph: AppGlyphs.paste,
                  label: context.tr('Clipboard import'),
                  onPressed: _import,
                ),
                PopupMenuItem(
                  glyph: AppGlyphs.refresh,
                  label: context.tr('Refresh'),
                  onPressed: _reload,
                ),
              ],
            ),
          ],
          body: FloatingFootBar(
            bar: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                16,
                6,
                _enabled ? 16 : 8,
                6,
              ),
              child: Row(
                spacing: 12,
                children: [
                  GlyphIcon(
                    _enabled ? AppGlyphs.appsList : AppGlyphs.info,
                    size: 20,
                    color: context.colorScheme.onSurfaceVariant,
                  ),
                  Expanded(
                    child: Text(
                      context.tr(
                        !_enabled
                            ? 'Access control is disabled'
                            : mode == 2
                            ? 'Only selected apps use the VPN'
                            : 'Selected apps bypass the VPN',
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote.of(context),
                    ),
                  ),
                  if (_enabled)
                    TonalChip(
                      label: '${context.tr('Selected')} ${selected.length}',
                      color: context.colorScheme.primary.opacity15,
                      foregroundColor: context.colorScheme.primary,
                    )
                  else
                    TonalButton(
                      size: TonalButtonSize.compact,
                      label: context.tr('Turn on'),
                      onPressed: () => _set('perAppEnabled', true),
                    ),
                ],
              ),
            ),
            body: snapshot.hasError
                ? NullStatus(
                    label: context.tr('Application query failed'),
                    description: BoxController.describe(snapshot.error!),
                    illustration: NullStatusIllustration.permission,
                    action: TonalButton(
                      size: TonalButtonSize.bar,
                      glyph: AppGlyphs.lockOpen,
                      label: context.tr('Application query'),
                      onPressed: _reload,
                    ),
                  )
                : !snapshot.hasData
                ? const Center(child: ActivityIndicator.page())
                : NullStatusSwitcher(
                    isEmpty: apps.isEmpty,
                    isSearching: _query.trim().isNotEmpty,
                    nullStatus: NullStatus(
                      label: context.tr('No results'),
                      illustration: NullStatusIllustration.apps,
                    ),
                    child: DisabledMask(
                      status: !_enabled,
                      child: Scrollbar(
                        controller: _scroll,
                        child: ListView.builder(
                          controller: _scroll,
                          itemCount: apps.length,
                          itemExtent:
                              72 *
                              MediaQuery.textScalerOf(context)
                                  .scale(1)
                                  .clamp(1.0, 1.4),
                          padding: EdgeInsets.only(
                            top: context.contentTopPadding,
                            bottom: context.bottomInset,
                          ),
                          itemBuilder: (context, index) {
                            final app = apps[index],
                                package = app['package'] as String;
                            return ListItem(
                              key: ValueKey(package),
                              leading: PackageIcon(package: package),
                              padding: const EdgeInsets.only(
                                left: 16,
                                right: 8,
                              ),
                              title: Text(
                                app['name'].toString(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                package,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Checkbox(
                                value: selected.contains(package),
                                onChanged: _enabled && !_saving
                                    ? (_) => _toggle(package)
                                    : null,
                              ),
                              onTap: () => _tapRow(package),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      );
    },
  );
}

class PackageIcon extends ConsumerStatefulWidget {
  const PackageIcon({super.key, required this.package});
  final String package;
  @override
  ConsumerState<PackageIcon> createState() => _PackageIconState();
}

class _PackageIconState extends ConsumerState<PackageIcon> {
  Future<Uint8List?>? _icon;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Memoise the request: a rebuild of the row (scroll, filter, selection, the
    // 1 Hz state tick) must not restart the FutureBuilder and re-request the icon.
    _icon ??= ref.read(boxControllerProvider).appIcon(widget.package);
  }

  @override
  void didUpdateWidget(PackageIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.package != widget.package) {
      _icon = ref.read(boxControllerProvider).appIcon(widget.package);
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 48,
    child: FutureBuilder<Uint8List?>(
      future: _icon,
      builder: (context, snapshot) => snapshot.data == null
          ? GlyphIcon(
              AppGlyphs.appsList,
              size: 32,
              color: context.colorScheme.onSurfaceVariant,
            )
          : Image.memory(
              snapshot.data!,
              width: 48,
              height: 48,
              gaplessPlayback: true,
            ),
    ),
  );
}
