import 'dart:async';
import 'dart:convert';

import '../widgets.dart';
import '../components/form.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// The auto-selector editor: a `type=autoselector` node that keeps probing the nodes of its source
/// groups and switches between them. Every field is written back onto the stored selector.
class AutoSelectorPage extends ConsumerStatefulWidget {
  const AutoSelectorPage({super.key, required this.id});
  final int id;
  @override
  ConsumerState<AutoSelectorPage> createState() => _AutoSelectorPageState();
}

class _AutoSelectorPageState extends ConsumerState<AutoSelectorPage>
    with WidgetsBindingObserver {
  Json _info = const {};
  Json _status = const {};
  bool _loading = true;
  bool _saving = false;
  String? _error;
  final Set<int> _gids = {};
  Timer? _statusTimer;

  @override
  void initState() {
    super.initState();
    if (widget.id > 0) {
      WidgetsBinding.instance.addObserver(this);
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
      _scheduleStatus();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _scheduleStatus();

  /// The status is a live read, but only while someone can see it: a backgrounded app
  /// or a route another page covers keeps its poll quiet instead of asking every 5s
  /// (the selector's own watch interval is 15s, so a faster read adds no information).
  void _scheduleStatus() {
    _statusTimer?.cancel();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    _statusTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || !(routeOf(context)?.isCurrent ?? true)) return;
      _loadStatus();
    });
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    if (widget.id > 0) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _load() async {
    final box = ref.read(boxControllerProvider);
    try {
      final data = json(await box.autoSelectorInfo(widget.id));
      if (!mounted) return;
      setState(() {
        _info = data;
        _gids
          ..clear()
          ..addAll(
            (data['gids'] as List? ?? const []).map((e) => (e as num).toInt()),
          );
        _loading = false;
      });
      await _loadStatus();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = BoxController.describe(error);
      });
    }
  }

  Future<void> _loadStatus() async {
    final box = ref.read(boxControllerProvider);
    try {
      final raw = await box.autoSelectorStatus();
      // The kernel answers JSON text (the nested member maps are not passed
      // through the platform codec); the host shadow answers a map.
      final decoded = raw is String ? jsonDecode(raw) : raw;
      if (mounted) setState(() => _status = json(decoded));
    } catch (error) {
      // The status is a live read; a service that is not running simply has none.
    }
  }

  Future<void> _pin(int memberId) async {
    final box = ref.read(boxControllerProvider);
    try {
      await box.autoSelectorPin(widget.id, memberId);
      if (mounted) await _load();
    } catch (error) {
      if (mounted) box.report(error);
    }
  }

  Future<void> _recheck() async {
    final box = ref.read(boxControllerProvider);
    try {
      await box.autoSelectorRecheck();
      if (mounted) await _loadStatus();
    } catch (error) {
      if (mounted) box.report(error);
    }
  }

  Future<void> _draftSave() async {
    setState(() => _saving = true);
    try {
      await ref
          .read(boxControllerProvider)
          .autoSelectorCreate(
            ref.read(boxControllerProvider).selectedConfigurationId,
            name: _info['name']?.toString().trim(),
          );
      if (mounted) context.safeNestedPop();
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = BoxController.describe(error);
        });
      }
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final box = ref.read(boxControllerProvider);
    try {
      await box.autoSelectorSave(widget.id, {..._info, 'gids': _gids.toList()});
      if (mounted) context.safeNestedPop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = BoxController.describe(error);
      });
    }
  }

  void _set(String key, Object? value) =>
      setState(() => _info = {..._info, key: value});

  @override
  Widget build(BuildContext context) {
    if (widget.id == 0) {
      return BoxPage(
        title: 'Auto selector',
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: context.tr('Save'),
          isLoading: _saving,
          onPressed: _saving ? null : _draftSave,
        ),
        error: _error,
        loading: _saving,
        absorbing: _saving,
        children: [
          generateSection(
            title: context.tr('Name'),
            items: [
              FormRow(
                title: context.tr('Name'),
                trailing: FormRowTextField(
                  initialValue: _info['name']?.toString() ?? '',
                  hintText: context.tr('Optional'),
                  onChanged: (value) => _set('name', value),
                ),
              ),
            ],
            footer: context.tr('The selector is created only when you save.'),
          ),
        ],
      );
    }
    if (_loading) {
      return BoxPage(
        title: 'Auto selector',
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: context.tr('Save'),
          isLoading: true,
          onPressed: null,
        ),
        loading: true,
        absorbing: true,
        children: const [],
      );
    }
    final groups = (_info['groups'] as List? ?? const [])
        .map((e) => json(e))
        .toList();
    return BoxPage(
      title: 'Auto selector',
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        isLoading: _saving,
        onPressed: _saving ? null : _save,
      ),
      actions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Refresh'),
          onPressed: _load,
        ),
      ],
      error: _error,
      loading: _saving,
      absorbing: _saving,
      children: [
        ..._statusSection(context),
        generateSection(
          title: context.tr('Filters'),
          items: [
            FormRow(
              title: context.tr('Name'),
              trailing: FormRowTextField(
                initialValue: '${_info['name'] ?? ''}',
                hintText: context.tr('Optional'),
                autocorrect: false,
                onChanged: (value) => _set('name', value),
              ),
            ),
            FormRow(
              title: context.tr('Name filter'),
              trailing: FormRowTextField(
                initialValue: '${_info['nameFilter'] ?? ''}',
                hintText: context.tr('Regex on the node name'),
                autocorrect: false,
                onChanged: (value) => _set('nameFilter', value),
              ),
            ),
            FormRow(
              title: context.tr('Country filter'),
              trailing: FormRowTextField(
                initialValue: '${_info['countryFilter'] ?? ''}',
                hintText: context.tr('Comma-separated country codes'),
                autocorrect: false,
                onChanged: (value) => _set('countryFilter', value),
              ),
            ),
            ListItem.toggle(
              title: Text(context.tr('Exclude unavailable')),
              value: _info['excludeUnavailable'] == true,
              onChanged: (value) => _set('excludeUnavailable', value),
            ),
          ],
        ),
        generateSection(
          title: context.tr('Scheduling'),
          items: [
            _number('Probe interval', 'intervalSec', unit: 's'),
            _number('Benchmark interval', 'benchIntervalSec', unit: 's'),
            _number('Watch interval', 'watchIntervalSec', unit: 's'),
            _number('Active size', 'activeSize'),
            _number('Expected', 'expected'),
          ],
        ),
        generateSection(
          title: context.tr('Probing'),
          items: [
            FormRow(
              title: context.tr('Test URL'),
              trailing: FormRowTextField(
                initialValue: '${_info['testURL'] ?? ''}',
                hintText: context.tr('Empty uses the network toolbox test URL'),
                keyboardType: TextInputType.text,
                autocorrect: false,
                onChanged: (value) => _set('testURL', value),
              ),
            ),
            FormRow(
              title: context.tr('Connectivity URL'),
              trailing: FormRowTextField(
                initialValue: '${_info['connectivityURL'] ?? ''}',
                hintText: context.tr('Empty uses the test URL'),
                keyboardType: TextInputType.text,
                autocorrect: false,
                onChanged: (value) => _set('connectivityURL', value),
              ),
            ),
            _number('Tolerance', 'toleranceMs', unit: 'ms'),
            _number('Max RTT', 'maxRTTms', unit: 'ms'),
            _number('Dial retries', 'dialRetries'),
            _number('Sampling', 'sampling'),
          ],
        ),
        generateSection(
          title: context.tr('Balancing'),
          items: [
            ListItem.toggle(
              title: Text(context.tr('Balance')),
              value: _info['balance'] == true,
              onChanged: (value) => _set('balance', value),
            ),
            if (_info['balance'] == true) ...[
              ListItem(
                title: Text(context.tr('Balance mode')),
                trailing: Text(
                  context.tr(
                    _balanceName('${_info['balanceMode'] ?? 'rotate'}'),
                  ),
                  style: context.listValueStyle,
                ),
                onTap: () async {
                  final picked = await showOptionSheet<String>(
                    context: context,
                    title: context.tr('Balance mode'),
                    options: [
                      for (final value in const ['rotate', 'sticky'])
                        (value, context.tr(_balanceName(value))),
                    ],
                    selected: '${_info['balanceMode'] ?? 'rotate'}',
                  );
                  if (picked != null && mounted) _set('balanceMode', picked);
                },
              ),
              _number('Balance interval', 'balanceIntervalSec', unit: 's'),
            ],
            ListItem.toggle(
              title: Text(context.tr('Interrupt on switch')),
              value: _info['interruptOnSwitch'] == true,
              onChanged: (value) => _set('interruptOnSwitch', value),
            ),
          ],
        ),
        generateSection(
          title: context.tr('Source groups'),
          items: [
            for (final group in groups)
              ListItem.checkbox(
                title: Text('${group['name']}'),
                value: _gids.contains((group['id'] as num?)?.toInt()),
                onChanged: (value) => setState(() {
                  final id = (group['id'] as num?)?.toInt() ?? 0;
                  if (value == true) {
                    _gids.add(id);
                  } else {
                    _gids.remove(id);
                  }
                }),
              ),
          ],
          footer: context.tr(
            'The selector only ranks the nodes of these groups.',
          ),
        ),
        generateSection(
          title: context.tr('Advanced'),
          items: [
            _number('Pool cap', 'poolCap'),
            _number('Build limit', 'buildLimit'),
            _number('Result validity', 'resultValidityMins', unit: 'min'),
          ],
        ),
      ],
    );
  }

  Widget _number(String title, String key, {String? unit}) {
    return FormRow(
      title: context.tr(title),
      trailing: FormRowTextField(
        initialValue: '${_info[key] ?? ''}',
        keyboardType: TextInputType.number,
        hintText: unit,
        onChanged: (value) => _set(key, int.tryParse(value)),
      ),
    );
  }

  String _balanceName(String value) => value == 'sticky' ? 'Sticky' : 'Rotate';

  /// The live view of the running selector: its phase and selection, then the ranked members,
  /// each one pin-able. A stopped service has no members to show.
  List<Widget> _statusSection(BuildContext context) {
    final autoNote = context.tr(
      'Refreshes every few seconds while this page is open.',
    );
    final phase = _status['phase']?.toString() ?? 'idle';
    if (phase == 'idle') {
      // The FFI driver owns the core, so this runtime has no live view of it: say that
      // instead of reporting "not running" for a selector the kernel is ranking.
      final external = _status['driver'] == 'ffi';
      return [
        generateSection(
          items: [
            ListItem(
              title: Text(context.tr('Status')),
              subtitle: Text(
                context.tr(
                  external
                      ? 'The kernel runs this selector directly; live ranking is not reported here'
                      : 'Not running',
                ),
              ),
            ),
          ],
          footer: autoNote,
        ),
      ];
    }
    final members = (_status['members'] as List? ?? const [])
        .map((e) => json(e))
        .toList();
    final pinnedId = (_status['pinned_id'] as num?)?.toInt() ?? -1;
    return [
      generateSection(
        title: context.tr('Status'),
        items: [
          ListItem(
            title: Text(context.tr('Phase')),
            trailing: Text(
              '${_status['core_phase'] ?? phase}',
              style: context.listValueStyle,
            ),
          ),
          ListItem(
            title: Text(context.tr('Selected')),
            subtitle: Text('${_status['selected_name'] ?? ''}'),
          ),
          ListItem(
            title: Text(context.tr('Pinned')),
            trailing: Text(
              pinnedId < 0 ? context.tr('Automatic') : '#$pinnedId',
              style: context.listValueStyle,
            ),
            onTap: () => _pin(-1),
          ),
          ListItem(
            title: Text(context.tr('Members')),
            subtitle: Text(
              '${_status['members_alive'] ?? 0} alive · ${_status['members_qualified'] ?? 0} qualified · ${_status['members_cooldown'] ?? 0} cooldown',
            ),
          ),
          ListItem(
            title: Text(context.tr('Last switch')),
            subtitle: Text(_lastSwitchLabel()),
          ),
          ListItem(
            title: Text(context.tr('Pool state')),
            trailing: Text(_poolStateLabel(), style: context.listValueStyle),
          ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.bolt),
            title: Text(context.tr('Recheck now')),
            onTap: _recheck,
          ),
        ],
        footer: autoNote,
      ),
      if (members.isNotEmpty)
        generateSection(
          title: context.tr('Ranking'),
          items: [
            for (final member in members)
              ListItem(
                title: Text('${member['name'] ?? member['tag']}'),
                subtitle: Text(_memberSummary(member)),
                trailing: member['id'] == pinnedId
                    ? const GlyphIcon(AppGlyphs.pin)
                    : null,
                onTap: () => _memberMenu(member),
              ),
          ],
        ),
    ];
  }

  /// When the core last changed its selection and why. The status feed already carries
  /// `last_switch_ms` and `last_switch_reason` (AutoSelectorStatus.toJson); showing them here
  /// is what makes a recent switch and the cap/quality reason visible instead of inferred.
  String _lastSwitchLabel() {
    final raw = (_status['last_switch_ms'] as num?)?.toInt() ?? 0;
    final reason = _status['last_switch_reason']?.toString().trim() ?? '';
    if (raw <= 0) return context.tr('No switch yet');
    final elapsed = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(raw),
    );
    final ago = elapsed.inDays > 0
        ? '${elapsed.inDays}d'
        : elapsed.inHours > 0
        ? '${elapsed.inHours}h'
        : elapsed.inMinutes > 0
        ? '${elapsed.inMinutes}m'
        : '${elapsed.inSeconds}s';
    return reason.isEmpty ? '$ago ago' : '$ago ago · $reason';
  }

  /// Suspended (the core believes the local network is down) and exhausted (every usable member
  /// has been tried for longer than the grace period) are the two reasons ranking stops picking.
  String _poolStateLabel() {
    if (_status['suspended'] == true) return context.tr('Suspended');
    final exhausted = (_status['exhausted_since_ms'] as num?)?.toInt() ?? 0;
    if (exhausted > 0) return context.tr('Exhausted');
    return context.tr('Healthy');
  }

  String _memberSummary(Json member) {
    final rank = (member['rank'] as num?)?.toInt() ?? 0;
    final state = member['state']?.toString() ?? '';
    final average = (member['average_ms'] as num?)?.toInt() ?? 0;
    final samples = (member['samples'] as num?)?.toInt() ?? 0;
    return '#$rank · $state · ${average}ms · $samples×';
  }

  Future<void> _memberMenu(Json member) async {
    final memberId = (member['id'] as num?)?.toInt() ?? -1;
    if (memberId < 0) {
      showAppBanner(
        context,
        context.tr('The live view cannot pin this member; use the editor'),
      );
      return;
    }
    final pinnedId = (_status['pinned_id'] as num?)?.toInt() ?? -1;
    final pinned = member['id'] == pinnedId;
    final picked = await showOptionSheet<String>(
      context: context,
      title: '${member['name'] ?? member['tag']}',
      options: [
        ('pin', context.tr('Pin')),
        ('auto', context.tr('Use automatic')),
      ],
      selected: pinned ? 'pin' : null,
    );
    if (!mounted) return;
    if (picked == 'pin') await _pin((member['id'] as num?)?.toInt() ?? -1);
    if (picked == 'auto') await _pin(-1);
  }
}
