import 'dart:math' as math;

import '../widgets.dart';
import '../components/data_subscription.dart';
import '../components/speed_gauge.dart';
import 'settings_pages.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// The batch test panel over the bridge's `groups.testSession`: one scope (a group, a selection or
/// the running connection), live progress with the latency histogram, the ranked best results, the
/// speed test's live curve, and the finished-session actions (sort, remove unavailable, connect).
class TestPanelPage extends ConsumerStatefulWidget {
  const TestPanelPage({
    super.key,
    this.speedOnly = false,
    this.profileIds = const [],
    this.initialSpeedMode,
  });

  /// Narrows the panel to one speed run: the latency/IP/session controls that
  /// belong to the general panel are hidden. The node card's speed entries used
  /// to pass it; they now open the kernel speed screen, so nothing sets it at
  /// the moment — kept because the panel's own layout still branches on it and
  /// the batch speed flow is reachable from Testing settings.
  final bool speedOnly;
  final List<int> profileIds;
  final int? initialSpeedMode;
  @override
  ConsumerState<TestPanelPage> createState() => _TestPanelPageState();
}

class _TestPanelPageState extends ConsumerState<TestPanelPage> {
  late int _kind;
  int? _groupId;
  bool _starting = false;
  // -1 follows the Testing settings' speed test mode until the picker changes it.
  late int _speedMode;

  /// F-UI-05: one stable instance for the whole page lifetime. The parent
  /// rebuilds on every relay tick (progress must move); an identical child
  /// widget is what lets Flutter skip the ranking subtree instead of replaying
  /// every row.
  late final Widget _rankingSection = _FastestServersSection(
    speedOnly: widget.speedOnly,
  );

  @override
  void initState() {
    super.initState();
    _kind = widget.speedOnly ? 2 : 0;
    _speedMode = widget.initialSpeedMode ?? -1;
  }

  List<Json> get _scopes => ref.read(boxControllerProvider).configurations;

  int get _effectiveSpeedMode {
    if (_speedMode >= 0) return _speedMode;
    final stored = ref.read(boxControllerProvider).settings['speedTestMode'];
    return stored is num ? stored.toInt() : 0;
  }

  int get _scopeId {
    if (_groupId != null) return _groupId!;
    final selected = ref.read(boxControllerProvider).selectedConfigurationId;
    if (selected > 0) return selected;
    // Nothing is selected yet, and Start would send an empty scope. Fall back to the first
    // configuration so the panel tests something; the Scope row names it.
    final profiles = ref.read(boxControllerProvider).configurations;
    return profiles.isEmpty
        ? 0
        : ((profiles.first['id'] as num?)?.toInt() ?? 0);
  }

  Future<void> _start() async {
    if (_starting) return;
    setState(() => _starting = true);
    final scopeId = _scopeId;
    final kind = _kind;
    try {
      if (widget.speedOnly) {
        if (widget.profileIds.isEmpty) return;
        await ref.read(boxControllerProvider).groupTestSessionStartChecked({
          'kind': 2,
          'profileIds': widget.profileIds,
          'speedMode': _effectiveSpeedMode,
        });
      } else {
        await ref.read(boxControllerProvider).groupTestSessionStartChecked({
          'kind': kind,
          'groupId': scopeId,
          'speedMode': kind == 2 ? _effectiveSpeedMode : -1,
        });
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  List<int> _failedIds(Json session) => [
    for (final row in rows(session['rows']))
      if (row['failed'] == true &&
          !(session['removed'] as List? ?? []).contains(row['id']))
        (row['id'] as num).toInt(),
  ];

  Future<void> _removeUnavailable(Json session) async {
    final ids = _failedIds(session);
    if (ids.isEmpty) return;
    final confirmed = await confirm(
      context,
      'Remove the unavailable profiles?',
      action: 'Delete',
    );
    if (!confirmed || !mounted) return;
    final answer = json(
      await ref.read(boxControllerProvider).groupTestSessionRemove(ids),
    );
    if (mounted) {
      final removed = (answer['removed'] as num? ?? 0).toInt();
      showAppBanner(
        context,
        context.tr('Removed N profiles').replaceFirst('N', '$removed'),
      );
    }
  }

  Widget _menuRow(String title, String label, VoidCallback onTap) => ListItem(
    title: Text(title),
    trailing: Text(label, style: context.listValueStyle),
    onTap: onTap,
  );

  Widget _histogram(Json session) {
    final histogram = json(session['histogram']);
    final edges = (histogram['edges'] as List? ?? const []);
    final bins = (histogram['bins'] as List? ?? const [])
        // A partial histogram can carry a non-numeric bin; skip it, don't throw.
        .whereType<num>()
        .map((e) => e.toInt())
        .toList();
    final peak = bins.fold<int>(1, math.max);
    Color band(int index) => index < 5
        ? context.colorScheme.primary
        : index < 10
        ? context.colorScheme.tertiary
        : context.colorScheme.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        SizedBox(
          height: 64,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 2,
            children: [
              for (final (index, count) in bins.indexed)
                Expanded(
                  child: Tooltip(
                    message: index < edges.length
                        ? '<= ${edges[index]} ms'
                        : '> ${edges.isEmpty ? 0 : edges.last} ms',
                    child: FractionallySizedBox(
                      heightFactor: count / peak,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: band(index),
                          borderRadius: AppRadius.xs,
                        ),
                        child: const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Row(
          spacing: 12,
          children: [
            Text(
              '${context.tr('Failed')}: ${(histogram['failed'] as num? ?? 0).toInt()}',
              style: context.listCaptionStyle,
            ),
            Text(
              '${context.tr('Connect only')}: ${(histogram['connectOnly'] as num? ?? 0).toInt()}',
              style: context.listCaptionStyle,
            ),
          ],
        ),
      ],
    );
  }

  Widget _speedLive(Json session) {
    final speed = json(session['speed']);
    final samples = (speed['samples'] as List? ?? const [])
        .map((sample) {
          if (sample is! List || sample.length < 3) return null;
          final down = sample[0], up = sample[1];
          if (down is! num || up is! num) return null;
          return <Object>[down.toDouble(), up.toDouble(), sample[2] == true];
        })
        .whereType<List<Object>>()
        .toList();
    final download = [
      for (final sample in samples)
        sample[2] == true ? 0.0 : sample[1] as double,
    ];
    final upload = [
      for (final sample in samples)
        sample[2] == true ? sample[1] as double : 0.0,
    ];
    final running = session['running'] == true;
    // The batch panel draws the speed screen's own curve, so its legend takes
    // the very same two distinct hues (never two strengths of one accent).
    final series = speedSeriesColors(context);
    final downloadColor = series.download;
    final uploadColor = series.upload;
    Widget legend(String label, double value, Color color) => Text(
      '● ${context.tr(label)}: ${speedRateText(value)}',
      style: context.listCaptionStyle.copyWith(color: color),
    );
    return generateSection(
      title: context.tr(running ? 'Testing now' : 'Last speed test'),
      items: [
        DecorationListItem(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 10,
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                spacing: 8,
                children: [
                  Flexible(
                    child: Text(
                      speed['name']?.toString() ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.title3.of(context, emphasized: true),
                    ),
                  ),
                  Text(
                    speed['stage']?.toString() ?? '',
                    style: context.listCaptionStyle,
                  ),
                ],
              ),
              Wrap(
                spacing: 12,
                children: [
                  legend(
                    'Download',
                    (speed['dlBps'] as num? ?? 0).toDouble(),
                    downloadColor,
                  ),
                  legend(
                    'Upload',
                    (speed['ulBps'] as num? ?? 0).toDouble(),
                    uploadColor,
                  ),
                  if ((speed['pingMs'] as num? ?? 0) > 0)
                    Text('${speed['pingMs']} ms'),
                ],
              ),
              if (speed['server']?.toString().isNotEmpty == true)
                Text(
                  '${speed['server']} (${speed['serverCountry']})',
                  style: context.listCaptionStyle,
                ),
              // The panel's curve and phase row are the speed screen's own widgets,
              // so a batch run and a single run move the same way.
              SpeedPhaseSteps(phase: speed['stage']?.toString()),
              const SizedBox(height: 6),
              SpeedCurves(
                key: const ValueKey('speed-curve'),
                download: download,
                upload: upload,
                height: 72,
                revision: samples.length,
                downloadColor: series.download,
                uploadColor: series.upload,
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Rendering reads only the session provider. The controller is used inside
    // button callbacks, where `read` is enough and must not subscribe the page
    // to every state event.
    final box = ref.read(boxControllerProvider);
    final session = ref.watch(testSessionProvider);
    final active = (session['kind'] as num? ?? -1).toInt() >= 0;
    final running = session['running'] == true;
    final finished = active && !running;
    final groupId = (session['groupId'] as num? ?? 0).toInt();
    final scopes = _scopes;
    return BoxDataSubscription(
      data: BoxData.testSession,
      child: Scaffold(
        title: context.tr(widget.speedOnly ? 'Speed test' : 'Test panel'),
        confirmationAction: running
            ? IconButtonData(
                glyph: AppGlyphs.playPause(1),
                tooltip: context.tr('Stop'),
                onPressed: () => box.groupTestSessionStop(),
              )
            : IconButtonData(
                glyph: AppGlyphs.playPause(0),
                tooltip: context.tr('Start'),
                isLoading: _starting,
                onPressed: _starting ? null : _start,
              ),
        menuItems: [
          if (!widget.speedOnly && finished && groupId > 0)
            PopupMenuItem(
              glyph: AppGlyphs.sort,
              label: context.tr('Sort'),
              onPressed: () => box.groupTestSessionSort(groupId),
            ),
          if (!widget.speedOnly && finished && _failedIds(session).isNotEmpty)
            PopupMenuItem(
              glyph: AppGlyphs.delete,
              label: context.tr('Remove unavailable'),
              onPressed: () => _removeUnavailable(session),
            ),
          if (finished)
            PopupMenuItem(
              glyph: AppGlyphs.close,
              label: context.tr('Dismiss'),
              onPressed: () => box.groupTestSessionDismiss(),
            ),
        ],
        // This page opens on a grouped section, so it keeps sectionsTopPadding
        // above the first header while the horizontal gutters and the foot follow
        // the same boxPagePadding contract as every other page body.
        body: ListView(
          shrinkWrap: true,
          padding: boxPagePadding(context)
              .copyWith(top: context.sectionsTopPadding),
          children: [
            generateSection(
              items: [
                if (!widget.speedOnly)
                  _menuRow(
                    context.tr('Test kind'),
                    switch (_kind) {
                      1 => context.tr('IP check'),
                      2 => context.tr('Speed test'),
                      _ => context.tr('Latency'),
                    },
                    () async {
                      final picked = await showOptionSheet<int>(
                        context: context,
                        title: context.tr('Test kind'),
                        selected: _kind,
                        options: [
                          for (final (value, label) in [
                            (0, 'Latency'),
                            (1, 'IP check'),
                            (2, 'Speed test'),
                          ])
                            (value, context.tr(label)),
                        ],
                      );
                      if (picked != null && mounted) {
                        setState(() => _kind = picked);
                      }
                    },
                  ),
                // A speed session measures one direction or both; the mode starts from the Testing
                // setting so the panel and the stored default agree until it is changed here.
                if (widget.speedOnly || _kind == 2)
                  _menuRow(
                    context.tr('Speed test mode'),
                    context.tr(speedTestModeName(_effectiveSpeedMode)),
                    () async {
                      final picked = await showOptionSheet<int>(
                        context: context,
                        title: context.tr('Speed test mode'),
                        selected: _effectiveSpeedMode,
                        options: [
                          for (final value in speedTestModes)
                            (value, context.tr(speedTestModeName(value))),
                        ],
                      );
                      if (picked != null && mounted) {
                        setState(() => _speedMode = picked);
                      }
                    },
                  ),
                if (!widget.speedOnly)
                  _menuRow(
                    context.tr('Scope'),
                    scopes
                            .where((profile) => profile['id'] == _scopeId)
                            .firstOrNull?['name']
                            ?.toString() ??
                        context.tr('None'),
                    () async {
                      final picked = await showOptionSheet<int>(
                        context: context,
                        title: context.tr('Scope'),
                        options: [
                          // A partial row (no numeric id) names nothing to
                          // scope by; listing it would throw on the cast.
                          for (final profile in scopes)
                            if ((profile['id'] as num?)?.toInt()
                                case final int id)
                              (id, profile['name'].toString()),
                        ],
                      );
                      if (picked != null && mounted) {
                        setState(() => _groupId = picked);
                      }
                    },
                  ),
              ],
            ),
            if (!active)
              const SizedBox.shrink()
            else ...[
              generateSection(
                title: context.tr('Progress'),
                items: [
                  DecorationListItem(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    title: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        Row(
                          spacing: 8,
                          children: [
                            Flexible(
                              child: Text(
                                session['scopeLabel']?.toString() ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.title3.of(
                                  context,
                                  emphasized: true,
                                ),
                              ),
                            ),
                            if (session['preparing'] == true)
                              Text(
                                context.tr('Preparing…'),
                                style: context.listCaptionStyle,
                              ),
                            if (session['stopping'] == true)
                              Text(
                                context.tr('Stopping…'),
                                style: context.listCaptionStyle,
                              ),
                          ],
                        ),
                        Row(
                          spacing: 12,
                          children: [
                            Text(
                              '${session['done'] ?? 0}/${session['total'] ?? 0}',
                              style: AppTextStyle.body.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                            Text(
                              '${context.tr('Ok')}: ${session['ok'] ?? 0}',
                              style: context.listCaptionStyle,
                            ),
                            Text(
                              '${context.tr('Failed')}: ${session['failed'] ?? 0}',
                              style: context.listCaptionStyle,
                            ),
                            if ((session['aborted'] as num? ?? 0) > 0)
                              Text(
                                '${context.tr('Aborted')}: ${session['aborted']}',
                                style: context.listCaptionStyle,
                              ),
                          ],
                        ),
                        LinearProgressIndicator(
                          value: (session['total'] as num? ?? 0).toInt() > 0
                              ? ((session['done'] as num? ?? 0).toInt() /
                                        (session['total'] as num).toInt())
                                    .clamp(0.0, 1.0)
                              : null,
                        ),
                        if (!running &&
                            (session['failure']?.toString() ?? 'NONE') !=
                                'NONE')
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              switch (session['failure'].toString()) {
                                'EMPTY' => context.tr('Nothing to test'),
                                'BUSY' => context.tr(
                                  'A test is already running',
                                ),
                                'UNREACHABLE' => context.tr(
                                  'The core service is unreachable',
                                ),
                                'CORE_DIED' => context.tr(
                                  'The core service died',
                                ),
                                _ => context.tr('The test did not finish'),
                              },
                              style: context.listCaptionStyle.copyWith(
                                color: context.colorScheme.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (!widget.speedOnly &&
                  session['countryMode'] != true &&
                  (session['histogram'] as Map? ?? {}).isNotEmpty &&
                  (session['kind'] as num).toInt() == 0)
                generateSection(
                  title: context.tr('Latency histogram'),
                  items: [
                    DecorationListItem(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      title: _histogram(session),
                    ),
                  ],
                ),
              // Keep the finished graph in the panel until the session is dismissed so the two
              // curves and their final figures remain inspectable after the test stops.
              if (session['speed'] != null) _speedLive(session),
              // F-UI-05: a stable widget instance over a structurally compared
              // view, so a progress-only relay (the common case while a batch
              // runs) does not replay the whole ranking list.
              _rankingSection,
            ],
          ],
        ),
      ),
    );
  }
}

/// F-UI-05: the ranked results, in their own consumer so the 200–400 ms session
/// relays that only move progress counters never reach these rows.
class _FastestServersSection extends ConsumerWidget {
  const _FastestServersSection({required this.speedOnly});

  final bool speedOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(testSessionRankingProvider);
    if (view.rows.isEmpty) return const SizedBox.shrink();
    final box = ref.read(boxControllerProvider);
    final running = view.running;
    return generateSection(
      title: context.tr('Fastest servers'),
      items: [
        for (final (index, ranked) in view.rows.indexed)
          ListItem(
            title: Text(
              ranked['name']?.toString().isNotEmpty == true
                  ? ranked['name'].toString()
                  : '#${ranked['profileId']}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              [
                if ((ranked['latency'] as num? ?? 0) > 0)
                  '${ranked['latency']} ms',
                if (ranked['dlSpeed']?.toString().isNotEmpty == true)
                  ranked['dlSpeed'].toString(),
                if (ranked['ulSpeed']?.toString().isNotEmpty == true)
                  '↑ ${ranked['ulSpeed']}',
                if (ranked['country']?.toString().isNotEmpty == true)
                  ranked['country'].toString(),
              ].join(' · '),
            ),
            trailing: !speedOnly && index == 0 && !running
                ? TextButton(
                    onPressed: () => box.configurationSelectProfile(
                      (ranked['profileId'] as num).toInt(),
                    ),
                    child: Text(context.tr('Connect')),
                  )
                : null,
            onTap: speedOnly || running
                ? null
                : () => box.configurationSelectProfile(
                    (ranked['profileId'] as num).toInt(),
                  ),
          ),
      ],
      footer: speedOnly
          ? null
          : context.tr('Tap a result to connect through it.'),
    );
  }
}
