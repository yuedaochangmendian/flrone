// Shared implementation for the network toolbox page.
//
// The toolbox owns the three network tools and the parameter page behind them.
// Traffic statistics was removed from the product; its ledger no longer exists.

import '../components/tool_icon.dart';
import '../widgets.dart';
import 'connectivity/connectivity_page.dart';
import 'logs_page.dart';
import 'settings.dart';
import 'settings_pages.dart';
import 'speed_test_page.dart';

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

class NetworkToolboxPage extends StatelessWidget {
  const NetworkToolboxPage({super.key});

  @override
  Widget build(BuildContext context) {
    // Three real tools plus one entry for all their parameters. The card
    // widgets own their press feedback; the settings rows write through the
    // shared controls.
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
        title: 'Tool settings',
        description: 'Test parameters and exit lookup',
        glyph: AppGlyphs.sliders,
        color: ToolColors.purple,
        size: _TileSize.tall,
        onTap: () => openPage(context, const ToolSettingsPage()),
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
            _gridRow(_unitHeight, [cards[0]]),
            const SizedBox(height: _spacing),
            // Two tall cards share the second row: connectivity and its parameters.
            SizedBox(
              height: _unitHeight * 2 + _spacing,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cards[1]),
                  const SizedBox(width: _spacing),
                  Expanded(child: cards[2]),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        restoreDefaultsAction(context, const [
          'testUrl',
          'speedTestMode',
          'exitCountryLookup',
          'exitLookupProvider',
        ]),
      ],
    );
  }
}

/// One page for the parameter groups the toolbox keeps: node tests, speed
/// test mode and exit detection, plus the general/core screens that used to sit
/// on the tools list. Traffic statistics was removed with the feature.
class ToolSettingsPage extends StatelessWidget {
  const ToolSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BoxPage(
      title: 'Tool settings',
      actions: [
        restoreDefaultsAction(context, const [
          'testUrl',
          'speedTestMode',
          'exitCountryLookup',
          'exitLookupProvider',
        ]),
      ],
      children: [
        generateSection(
          title: context.tr('Node tests'),
          items: [SettingText('Test URL', 'testUrl')],
          footer: context.tr('Used by node latency tests and the toolbox.'),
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
          ],
          footer: context.tr('Controls how download and upload are measured.'),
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
        // The service, connection, behaviour, log and core settings live here
        // now: the tools list keeps only the tools themselves.
        generateSection(
          title: context.tr('App settings'),
          items: [
            ToolEntry(
              glyph: AppGlyphs.settings,
              color: ToolColors.blue,
              title: context.tr('General'),
              subtitle: context.tr('Service mode, connections and behaviour'),
              page: const GeneralPage(),
            ),
            ToolEntry(
              glyph: AppGlyphs.cpu,
              color: ToolColors.burntOrange,
              title: context.tr('Core'),
              subtitle: context.tr('Version, Clash API, certificates and NTP'),
              page: const CorePage(),
            ),
            ToolEntry(
              glyph: AppGlyphs.logs,
              color: ToolColors.teal,
              title: context.tr('Logs'),
              subtitle: context.tr('Kernel and app logs'),
              page: const LogsPage(),
            ),
          ],
        ),
      ],
    );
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
        duration: context.motionDuration(const Duration(milliseconds: 180)),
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
