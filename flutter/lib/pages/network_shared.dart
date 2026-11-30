// Shared implementation for the traffic statistics and network toolbox pages.
//
// The two pages navigate to each other: the statistics page's settings action
// opens the toolbox, and the toolbox's traffic card opens the statistics page.
// Keeping both implementations in this one neutral library (with the original
// page libraries re-exporting it) turns that mutual import into a one-way
// dependency on this file and removes the import cycle. No widget code is
// duplicated; the public import paths and symbols are unchanged.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../components/speed_gauge.dart';
import '../components/tool_icon.dart';
import '../providers/box_providers.dart';
import '../services/site_icon_cache.dart';
import '../services/traffic_stats.dart';
import '../widgets.dart';
import 'connectivity/connectivity_page.dart';
import 'settings_pages.dart';
import 'speed_test.dart';

enum _Period { day, week, month }

/// Traffic statistics: the enable switch, day/week/month periods with date navigation, the
/// total ring with upload/download and the proxy/direct split, rule hits and the domain/node
/// ranking. The ledger is sampled from the core's totals and the host's attribution poller.
class TrafficStatsPage extends StatefulWidget {
  const TrafficStatsPage({super.key, this.ledger});

  /// Test seam; the app uses the store's live ledger.
  final TrafficLedger? ledger;

  @override
  State<TrafficStatsPage> createState() => _TrafficStatsPageState();
}

class _TrafficStatsPageState extends State<TrafficStatsPage> {
  _Period _period = _Period.day;
  DateTime _anchor = DateTime.now();
  bool _rankingNodes = false;

  TrafficStatsStore get _store => TrafficStatsStore.instance;
  TrafficLedger get _ledger => widget.ledger ?? _store.ledger;

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  (DateTime, DateTime) get _range {
    final anchor = DateTime(_anchor.year, _anchor.month, _anchor.day);
    return switch (_period) {
      _Period.day => (anchor, anchor),
      _Period.week => (
        anchor.subtract(Duration(days: anchor.weekday - 1)),
        anchor.add(Duration(days: 7 - anchor.weekday)),
      ),
      _Period.month => (
        DateTime(anchor.year, anchor.month, 1),
        DateTime(anchor.year, anchor.month + 1, 0),
      ),
    };
  }

  String get _title => switch (_period) {
    _Period.day =>
      '${_anchor.year}-${_two(_anchor.month)}-${_two(_anchor.day)}',
    _Period.week =>
      '${_two(_range.$1.month)}-${_two(_range.$1.day)} ~ ${_two(_range.$2.month)}-${_two(_range.$2.day)}',
    _Period.month => '${_anchor.year}-${_two(_anchor.month)}',
  };

  static String _two(int value) => value.toString().padLeft(2, '0');

  bool get _canGoForward => _range.$2.isBefore(_today);

  void _move(int direction) {
    setState(() {
      _anchor = switch (_period) {
        _Period.day => _anchor.add(Duration(days: direction)),
        _Period.week => _anchor.add(Duration(days: 7 * direction)),
        _Period.month => DateTime(_anchor.year, _anchor.month + direction, 1),
      };
    });
  }

  _Totals _totals() {
    final (from, to) = _range;
    final totals = _Totals();
    for (
      var day = from;
      !day.isAfter(to);
      day = day.add(const Duration(days: 1))
    ) {
      final traffic = _ledger.day(day);
      if (traffic == null) continue;
      totals
        ..up += traffic.up
        ..down += traffic.down
        ..proxyUp += traffic.proxyUp
        ..proxyDown += traffic.proxyDown
        ..directUp += traffic.directUp
        ..directDown += traffic.directDown;
      totals.merge(totals.hosts, traffic.hosts);
      totals.merge(totals.nodes, traffic.nodes);
      totals.merge(totals.rules, traffic.rules);
    }
    return totals;
  }

  /// The ledger's switches moved to the network toolbox; the action opens them there.
  void _openToolbox() => openPage(context, const NetworkToolboxPage());

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final totals = _totals();
        final rules = totals.sorted(totals.rules);
        final ranking = totals.sorted(
          _rankingNodes ? totals.nodes : totals.hosts,
        );
        return BoxPage(
          title: 'Traffic statistics',
          actions: [
            IconButtonData(
              glyph: AppGlyphs.settings,
              tooltip: context.tr('Settings'),
              onPressed: _openToolbox,
            ),
          ],
          children: [
            const SizedBox(height: 8),
            if (!_store.enabled) ...[
              _DisabledCard(onOpen: _openToolbox),
              const SizedBox(height: 16),
            ],
            SegmentedControl<_Period>(
              segments: [
                (_Period.day, context.tr('Today')),
                (_Period.week, context.tr('This week')),
                (_Period.month, context.tr('This month')),
              ],
              value: _period,
              onChanged: (value) => setState(() {
                _period = value;
                _anchor = DateTime.now();
              }),
            ),
            const SizedBox(height: 12),
            _DateNav(
              title: _title,
              onPrevious: () => _move(-1),
              onNext: _canGoForward ? () => _move(1) : null,
            ),
            const SizedBox(height: 12),
            _SummaryCard(totals: totals),
            const SizedBox(height: 20),
            Text(context.tr('Rule hits'), style: context.listTitleStyle),
            const SizedBox(height: 8),
            _RankingCard(
              entries: rules,
              empty: context.tr('No data'),
              icon: (_) => GlyphIcon(
                AppGlyphs.rules,
                size: 22,
                color: context.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            Text(context.tr('Ranking'), style: context.listTitleStyle),
            const SizedBox(height: 8),
            SegmentedControl<bool>(
              segments: [
                (false, context.tr('Domain')),
                (true, context.tr('Node')),
              ],
              value: _rankingNodes,
              onChanged: (value) => setState(() => _rankingNodes = value),
            ),
            const SizedBox(height: 8),
            _RankingCard(
              entries: ranking,
              empty: context.tr('No data'),
              icon: (name) => _rankingNodes
                  ? GlyphIcon(
                      AppGlyphs.proxies,
                      size: 22,
                      color: context.colorScheme.onSurfaceVariant,
                    )
                  : _DomainIcon(domain: name, enabled: _store.webIcons),
            ),
          ],
        );
      },
    );
  }
}

class _Totals {
  int up = 0;
  int down = 0;
  int proxyUp = 0;
  int proxyDown = 0;
  int directUp = 0;
  int directDown = 0;
  final Map<String, TrafficSlice> hosts = {};
  final Map<String, TrafficSlice> nodes = {};
  final Map<String, TrafficSlice> rules = {};

  int get total => up + down;
  int get proxy => proxyUp + proxyDown;
  int get direct => directUp + directDown;

  void merge(
    Map<String, TrafficSlice> target,
    Map<String, TrafficSlice> source,
  ) {
    for (final entry in source.entries) {
      target
          .putIfAbsent(entry.key, TrafficSlice.new)
          .add(entry.value.up, entry.value.down);
    }
  }

  List<MapEntry<String, TrafficSlice>> sorted(Map<String, TrafficSlice> map) =>
      map.entries.toList()
        ..sort((a, b) => b.value.total.compareTo(a.value.total));
}

/// Recording is off: there is nothing to chart yet, and the switch that turns it on (with the
/// rest of the ledger's settings) is on the network toolbox now.
class _DisabledCard extends StatelessWidget {
  const _DisabledCard({required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => BoxPanel(
    child: ListItem(
      leading: const GlyphIcon(AppGlyphs.dataUsage, size: 22),
      title: Text(context.tr('Traffic statistics is off')),
      subtitle: Text(
        context.tr(
          'Off by default; recording starts when enabled and stays on this device',
        ),
      ),
      trailing: Text(
        context.tr('Open network toolbox'),
        style: AppTextStyle.footnote
            .of(context)
            .copyWith(color: context.colorScheme.primary),
      ),
      onTap: onOpen,
    ),
  );
}

class _DateNav extends StatelessWidget {
  const _DateNav({
    required this.title,
    required this.onPrevious,
    required this.onNext,
  });
  final String title;
  final VoidCallback onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconButton(
        tooltip: context.tr('Previous'),
        icon: const GlyphIcon(AppGlyphs.chevronBack, size: 20),
        onPressed: onPrevious,
      ),
      Expanded(
        child: Text(
          title,
          textAlign: TextAlign.center,
          style: AppTextStyle.headline.of(context, emphasized: true).toTabular,
        ),
      ),
      IconButton(
        tooltip: context.tr('Next'),
        icon: const GlyphIcon(AppGlyphs.chevronForward, size: 20),
        onPressed: onNext,
      ),
    ],
  );
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.totals});
  final _Totals totals;

  @override
  Widget build(BuildContext context) {
    return BoxPanel(
      child: Row(
        children: [
          _TotalRing(proxy: totals.proxy, direct: totals.direct),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SummaryRow(
                  label: context.tr('Upload'),
                  value: totals.up,
                  color: secondSeriesColor(context),
                ),
                const SizedBox(height: 10),
                _SummaryRow(
                  label: context.tr('Download'),
                  value: totals.down,
                  color: context.colorScheme.primary,
                ),
                const SizedBox(height: 14),
                Text(
                  '${context.tr('Proxy')} ${bytes(totals.proxy)} · ${context.tr('Direct')} ${bytes(totals.direct)}',
                  style: context.listCaptionStyle,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.label,
    required this.value,
    required this.color,
  });
  final String label;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      DecoratedBox(
        decoration: ShapeDecoration(color: color, shape: AppShape.circle),
        child: const SizedBox.square(dimension: 8),
      ),
      const SizedBox(width: 8),
      Expanded(child: Text(label, style: context.listSubtitleStyle)),
      Text(
        bytes(value),
        style: AppTextStyle.footnote.of(context, emphasized: true).toTabular,
      ),
    ],
  );
}

class _TotalRing extends StatelessWidget {
  const _TotalRing({required this.proxy, required this.direct});
  final int proxy;
  final int direct;

  @override
  Widget build(BuildContext context) {
    final total = proxy + direct;
    final value = bytes(total).split(' ');
    final size = 132.0;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: Size.square(size),
            painter: _RingPainter(
              track: SurfaceLevel.inset.colorOf(context.colorScheme),
              primary: context.colorScheme.primary,
              secondary: secondSeriesColor(context),
              proxyFraction: total == 0 ? 0 : proxy / total,
              directFraction: total == 0 ? 0 : direct / total,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value.first,
                style: AppTextStyle.title1
                    .of(context, emphasized: true)
                    .toTabular,
              ),
              Text(
                value.last,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.track,
    required this.primary,
    required this.secondary,
    required this.proxyFraction,
    required this.directFraction,
  });

  final Color track;
  final Color primary;
  final Color secondary;
  final double proxyFraction;
  final double directFraction;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width / 16;
    final center = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(
      center: center,
      radius: size.width / 2 - stroke / 2,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawArc(rect, 0, math.pi * 2, false, paint);
    if (proxyFraction <= 0 && directFraction <= 0) return;
    const start = -math.pi / 2;
    final proxySweep = math.pi * 2 * proxyFraction;
    final directSweep = math.pi * 2 * directFraction;
    canvas.drawArc(rect, start, proxySweep, false, paint..color = primary);
    canvas.drawArc(
      rect,
      start + proxySweep,
      directSweep,
      false,
      paint..color = secondary,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.proxyFraction != proxyFraction ||
      old.directFraction != directFraction ||
      old.track != track ||
      old.primary != primary ||
      old.secondary != secondary;
}

class _RankingCard extends StatelessWidget {
  const _RankingCard({
    required this.entries,
    required this.empty,
    required this.icon,
  });
  final List<MapEntry<String, TrafficSlice>> entries;
  final String empty;
  final Widget Function(String name) icon;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return BoxPanel(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Center(child: Text(empty, style: context.listCaptionStyle)),
        ),
      );
    }
    return generateSection(
      items: [
        for (final entry in entries.take(10))
          ListItem(
            leading: icon(entry.key),
            title: Text(
              entry.key,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(
              bytes(entry.value.total),
              style: context.listValueStyle.toTabular,
            ),
          ),
      ],
    );
  }
}

class _DomainIcon extends StatefulWidget {
  const _DomainIcon({required this.domain, required this.enabled});
  final String domain;
  final bool enabled;

  @override
  State<_DomainIcon> createState() => _DomainIconState();
}

class _DomainIconState extends State<_DomainIcon> {
  File? _file;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_DomainIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.domain != widget.domain ||
        oldWidget.enabled != widget.enabled) {
      _load();
    }
  }

  void _load() {
    final domain = widget.domain;
    _file = SiteIconCache.instance.peek(domain);
    if (!widget.enabled || !domain.contains('.')) return;
    SiteIconCache.instance.get(domain).then((file) {
      if (!mounted || widget.domain != domain) return;
      setState(() => _file = file);
    });
  }

  @override
  Widget build(BuildContext context) {
    // 6dp on a 24px favicon sits between AppCorner.xs/sm; kept so the icon and its
    // fallback stay visually matched, not an intended new token.
    final fallback = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: ColoredBox(
        color: SurfaceLevel.inset.colorOf(context.colorScheme),
        child: SizedBox.square(
          dimension: 24,
          child: Center(
            child: Text(
              widget.domain.isEmpty
                  ? '?'
                  : widget.domain.characters.first.toUpperCase(),
              style: context.listCaptionStyle,
            ),
          ),
        ),
      ),
    );
    final file = _file;
    if (!widget.enabled || file == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.file(
        file,
        width: 24,
        height: 24,
        cacheWidth: 48,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

// The network tools and their parameters, in one page. The cards keep Bettbox's
// toolbox grid (a fixed 92dp unit, an 8dp gutter and small/wide/tall tiles, with
// each tool's knobs behind a sheet), while the foreground glyphs follow
// FlClash's toolbox look: bare line icons. Each card also carries Bettbox's
// oversized background icon, mapped from the same tool glyph, and on press the
// watermark, the foreground glyph and the title all ease to the entry's colour
// over 180 ms. The card paints no wash of its own.
//
// The speed-test modes belong to the control built here; test_panel_page.dart reaches
// them through widgets.dart -> settings_pages.dart.

const exitLookupProviders = [
  'auto',
  'ip-api',
  'ipwho',
  'ipinfo',
  'ipapi-co',
  'freeipapi',
];

/// ip-api's free endpoint is plain HTTP: name that in the picker instead of letting the choice
/// look like it did nothing (it falls back to the default order).
String exitLookupProviderName(String value) =>
    value == 'ip-api' ? 'Lookup provider cleartext' : value;

enum _TileSize { small, wide, tall }

class NetworkToolboxPage extends ConsumerWidget {
  const NetworkToolboxPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The only setting this page renders is the Simple download URL visibility,
    // which `_SimpleDownloadRow` watches on its own inside the tool-settings
    // sheet. The broad state watch was redundant and rebuilt the grid on every
    // unrelated tick; this page has no per-build setting reads.
    final store = TrafficStatsStore.instance;

    void openRetention() => showAppDialog<void>(
      context,
      child: Builder(
        builder: (dialogContext) => _RetentionDialog(store: store),
      ),
    );

    void openTrafficSettings() => openForm<void>(
      context,
      _TrafficSettingsSheet(store: store, openRetention: openRetention),
    );

    // Three real tools plus one entry for all their parameters. The card
    // widgets own their press feedback; the settings rows write through the
    // shared controls and the traffic store.
    final cards = <Widget>[
      _ToolCard(
        title: 'Speed test',
        description: 'Measure download, upload speed and latency',
        glyph: AppGlyphs.speed,
        color: ToolColors.blue,
        size: _TileSize.wide,
        onTap: () => openPage(context, const SpeedTestPage()),
      ),
      _ToolCard(
        title: 'Connectivity test',
        description: 'Check whether common services are reachable',
        glyph: AppGlyphs.link,
        color: ToolColors.cyan,
        size: _TileSize.tall,
        onTap: () => openPage(context, const ConnectivityPage()),
      ),
      _ToolCard(
        title: 'Traffic statistics',
        description: 'View traffic by day, week or month',
        glyph: AppGlyphs.dataUsage,
        color: ToolColors.green,
        onTap: () => openPage(context, const TrafficStatsPage()),
      ),
      _ToolCard(
        title: 'Tool settings',
        description: 'Test parameters, traffic retention and exit lookup',
        glyph: AppGlyphs.sliders,
        color: ToolColors.purple,
        onTap: () => openPage(
          context,
          ToolSettingsPage(openTrafficSettings: openTrafficSettings),
        ),
      ),
    ];

    return BoxPage(
      title: 'Network toolbox',
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          context.contentTopPadding,
          16,
          24 + context.bottomInset,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Full-width speed test.
            _gridRow(_unitHeight, [cards[0]]),
            const SizedBox(height: _spacing),
            // Tall connectivity card on the left, two small cards stacked right.
            SizedBox(
              height: _unitHeight * 2 + _spacing,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cards[1]),
                  const SizedBox(width: _spacing),
                  Expanded(
                    child: Column(
                      children: [
                        SizedBox(height: _unitHeight, child: cards[2]),
                        const SizedBox(height: _spacing),
                        SizedBox(height: _unitHeight, child: cards[3]),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        restoreDefaultsAction(context, const [
          'testUrl',
          'urlTestTimeoutMs',
          'testConcurrent',
          'directTestUrl',
          'speedTestMode',
          'speedTestTimeoutMs',
          'simpleDlUrl',
          'exitCountryLookup',
          'exitLookupProvider',
        ]),
      ],
    );
  }
}

/// One page for the four parameter groups that used to be separate toolbox
/// cards/sheets. Keeping them together makes the toolbox a grid of tools again
/// while every knob stays one tap away.
class ToolSettingsPage extends ConsumerWidget {
  const ToolSettingsPage({super.key, required this.openTrafficSettings});

  final VoidCallback openTrafficSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Every row here watches its own setting through `settingsProvider.select`
    // (see `Setting*` controls and `_SimpleDownloadRow`), so a broad state watch
    // only rebuilt the static rows on unrelated state changes.
    return BoxPage(
      title: 'Tool settings',
      actions: [
        restoreDefaultsAction(context, const [
          'testUrl',
          'urlTestTimeoutMs',
          'testConcurrent',
          'directTestUrl',
          'speedTestMode',
          'speedTestTimeoutMs',
          'simpleDlUrl',
          'exitCountryLookup',
          'exitLookupProvider',
        ]),
      ],
      children: [
        generateSection(
          title: context.tr('Node tests'),
          items: [
            SettingText('Test URL', 'testUrl'),
            SettingNumber(
              'Test timeout',
              'urlTestTimeoutMs',
              min: 1,
              unit: 'ms',
            ),
            SettingNumber(
              'Concurrent tests',
              'testConcurrent',
              min: 1,
              max: 499,
            ),
            SettingText('Direct test URL', 'directTestUrl'),
          ],
        ),
        generateSection(
          title: context.tr('Speed test settings'),
          items: [
            SettingChoice<int>(
              'Speed test mode',
              'speedTestMode',
              options: speedTestModes,
              text: speedTestModeName,
            ),
            SettingNumber(
              'Speed test timeout',
              'speedTestTimeoutMs',
              min: 1,
              unit: 'ms',
            ),
            // Consumer-aware so the row appears the moment mode 3 is picked.
            const _SimpleDownloadRow(),
          ],
        ),
        generateSection(
          title: context.tr('Traffic statistics settings'),
          items: [
            ListItem(
              leading: const GlyphIcon(AppGlyphs.sliders),
              title: Text(context.tr('Traffic statistics settings')),
              trailing: const GlyphIcon(AppGlyphs.chevronForward, size: 18),
              onTap: openTrafficSettings,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Exit detection'),
          items: [
            SettingToggle('Look up exit country', 'exitCountryLookup'),
            SettingChoice<String>(
              'Lookup provider',
              'exitLookupProvider',
              options: exitLookupProviders,
              text: exitLookupProviderName,
            ),
          ],
        ),
      ],
    );
  }
}

/// The traffic sheet rebuilds its rows from the store so the details switch
/// follows the recording switch immediately. Building the toggles inside the
/// builder keeps each onChanged bound to the store's current state.
class _TrafficSettingsSheet extends StatelessWidget {
  const _TrafficSettingsSheet({
    required this.store,
    required this.openRetention,
  });
  final TrafficStatsStore store;
  final VoidCallback openRetention;

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Traffic statistics settings',
    children: [
      AnimatedBuilder(
        animation: store,
        builder: (sheetContext, _) => generateSection(
          items: [
            ListItem.toggle(
              title: Text(sheetContext.tr('Enable traffic statistics')),
              subtitle: Text(
                sheetContext.tr(
                  'Off by default; recording starts when enabled and stays on this device',
                ),
              ),
              value: store.enabled,
              onChanged: store.setEnabled,
            ),
            ListItem.toggle(
              title: Text(sheetContext.tr('Record details')),
              subtitle: Text(
                sheetContext.tr(
                  'Record the destination, app, node and rule of the traffic; off records totals only',
                ),
              ),
              value: store.details,
              onChanged: store.enabled ? store.setDetails : null,
            ),
            ListItem.toggle(
              title: Text(sheetContext.tr('Show website icons')),
              subtitle: Text(
                sheetContext.tr(
                  'Fetch the site icon first, fall back to the Google icon service and cache it locally',
                ),
              ),
              value: store.webIcons,
              onChanged: store.setWebIcons,
            ),
            ListItem(
              title: Text(sheetContext.tr('Data retention')),
              subtitle: Text(
                '${store.retentionDays} ${sheetContext.tr('days')}',
              ),
              onTap: openRetention,
            ),
            ListItem(
              title: Text(
                sheetContext.tr('Clear data'),
                style: TextStyle(color: sheetContext.colorScheme.error),
              ),
              onTap: () async {
                if (await confirm(
                      sheetContext,
                      'Clear all traffic statistics?',
                      action: 'Clear',
                    ) &&
                    sheetContext.mounted) {
                  await store.clear();
                }
              },
            ),
          ],
        ),
      ),
    ],
  );
}

/// The Simple download URL row lives in its own Consumer so it appears as soon
/// as the mode changes, without rebuilding the whole sheet's static rows.
class _SimpleDownloadRow extends ConsumerWidget {
  const _SimpleDownloadRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(settingsProvider.select((s) => s['speedTestMode']));
    return mode == 3
        ? SettingText(
            'Simple download URL',
            'simpleDlUrl',
            hint: 'A file of known size used to measure throughput',
          )
        : const SizedBox.shrink();
  }
}

/// A grid row of `_unitHeight`-tall cells with Bettbox's 8dp gutter. The two
/// columns share the remaining width equally; a wide card takes the row alone.
const _unitHeight = 92.0;
const _spacing = 8.0;

Widget _gridRow(double height, List<Widget> children) => SizedBox(
  height: height,
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, child) in children.indexed) ...[
        if (index > 0) const SizedBox(width: _spacing),
        Expanded(child: child),
      ],
    ],
  ),
);

/// A single Bettbox-layout toolbox card. Small and wide cards occupy one unit,
/// tall cards two. The glyph is a bare FlClash-style line icon; pressing or
/// hovering eases it to the entry's colour, and the card itself stays unwashed.
class _ToolCard extends StatefulWidget {
  const _ToolCard({
    required this.title,
    required this.description,
    required this.glyph,
    required this.color,
    required this.onTap,
    this.size = _TileSize.small,
  });

  final String title, description;
  final Glyph glyph;
  final ToolColor color;
  final VoidCallback onTap;
  final _TileSize size;

  @override
  State<_ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<_ToolCard> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  bool get _active =>
      _states.value.contains(WidgetState.pressed) ||
      _states.value.contains(WidgetState.hovered);

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final tall = widget.size == _TileSize.tall;
    final wide = widget.size == _TileSize.wide;
    final resolved = widget.color.resolve(scheme.brightness);
    final watermarkSize = switch (widget.size) {
      _TileSize.wide => 68.0,
      _TileSize.tall => 84.0,
      _TileSize.small => 52.0,
    };

    // Three surfaces answer the press: the bare tool glyph, the oversized
    // background watermark mapped from the same glyph, and the title. Each
    // eases between an idle and a pressed tone over Bettbox's 180 ms. The
    // colour is computed inside the listenable builder: the card's own
    // ListenableBuilder only rebuilds the Card, so a colour captured in build()
    // would never see the press state.
    Widget animatedColor(
      Color idle,
      Color active,
      Widget Function(Color color) builder,
    ) => ListenableBuilder(
      listenable: _states,
      builder: (context, _) => TweenAnimationBuilder<Color?>(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        tween: ColorTween(end: _active ? active : idle),
        builder: (_, color, _) => builder(color ?? idle),
      ),
    );
    Widget glyphIcon(double size) => animatedColor(
      scheme.onSurfaceVariant,
      resolved,
      (color) => GlyphIcon(widget.glyph, size: size, color: color),
    );
    Widget titleText(TextStyle style) => animatedColor(
      scheme.onSurface,
      resolved,
      (color) => Text(
        context.tr(widget.title),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(color: color),
      ),
    );

    final titleStyle =
        (wide || tall ? AppTextStyle.subheadline : AppTextStyle.body)
            .of(context, emphasized: true)
            .copyWith(color: scheme.onSurface);
    final descStyle =
        (wide || tall ? AppTextStyle.footnote : AppTextStyle.caption1)
            .of(context)
            .copyWith(color: scheme.onSurfaceVariant, height: 1.3);

    Widget content;
    if (wide) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            glyphIcon(28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  titleText(titleStyle),
                  const SizedBox(height: 4),
                  Text(
                    context.tr(widget.description),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: descStyle,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 24),
          ],
        ),
      );
    } else if (tall) {
      content = Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            glyphIcon(26),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.bottomStart,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    titleText(titleStyle),
                    const SizedBox(height: 6),
                    Text(
                      context.tr(widget.description),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: descStyle,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      content = Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                glyphIcon(20),
                const SizedBox(width: 10),
                Expanded(child: titleText(titleStyle)),
              ],
            ),
            const Spacer(),
            Text(
              context.tr(widget.description),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: descStyle,
            ),
          ],
        ),
      );
    }

    // Bettbox's watermark: the tool's own glyph, oversized and hung off the
    // bottom-end corner behind the text. It is decorative, so it stays out of
    // semantics and pointer routing; the card's rounded shape clips it.
    final layered = ClipRRect(
      borderRadius: AppRadius.lg,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.hardEdge,
        children: [
          PositionedDirectional(
            end: -10,
            bottom: -14,
            child: ExcludeSemantics(
              child: IgnorePointer(
                child: animatedColor(
                  resolved.withValues(alpha: 0.10),
                  resolved.withValues(alpha: 0.24),
                  (color) => GlyphIcon(
                    widget.glyph,
                    size: watermarkSize,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
          content,
        ],
      ),
    );

    // Pointer/focus feedback is published to a private controller; the card
    // paints no wash or band of its own, so press tint stays on the glyphs and
    // the title.
    return Listener(
      onPointerDown: (_) => _states.update(WidgetState.pressed, true),
      onPointerUp: (_) => _states.update(WidgetState.pressed, false),
      onPointerCancel: (_) => _states.update(WidgetState.pressed, false),
      child: MouseRegion(
        onEnter: (_) => _states.update(WidgetState.hovered, true),
        onExit: (_) => _states.update(WidgetState.hovered, false),
        child: ListenableBuilder(
          listenable: _states,
          builder: (context, _) => Card(
            onPressed: widget.onTap,
            radius: AppCorner.lg,
            pressTint: const Color(0x00000000),
            statesController: _states,
            padding: EdgeInsets.zero,
            child: SizedBox.expand(child: layered),
          ),
        ),
      ),
    );
  }
}

class _RetentionDialog extends StatelessWidget {
  const _RetentionDialog({required this.store});
  final TrafficStatsStore store;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: context.tr('Data retention'),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final days in [7, 30, 90])
          ListItem(
            title: Text('$days ${context.tr('days')}'),
            trailing: store.retentionDays == days
                ? const GlyphIcon(AppGlyphs.check, size: 18)
                : null,
            onTap: () {
              store.setRetention(days);
              Navigator.pop(context);
            },
          ),
      ],
    ),
  );
}
