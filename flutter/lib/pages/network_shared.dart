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

class NetworkToolboxPage extends StatelessWidget {
  const NetworkToolboxPage({super.key});

  @override
  Widget build(BuildContext context) {
    // FlClash's tools grid: equal cards, a centred glyph over the title, two
    // per row. The general/core/log screens are cards here rather than rows
    // buried inside Tool settings.
    final cards = <Widget>[
      _ToolCard(
        title: 'Speed test',
        glyph: AppGlyphs.speed,
        color: ToolColors.blue,
        onTap: () => openPage(context, const SpeedTestPage()),
      ),
      _ToolCard(
        title: 'Connectivity test',
        glyph: AppGlyphs.link,
        color: ToolColors.cyan,
        onTap: () => openPage(context, const ConnectivityPage()),
      ),
      _ToolCard(
        title: 'Tool settings',
        glyph: AppGlyphs.sliders,
        color: ToolColors.purple,
        onTap: () => openPage(context, const ToolSettingsPage()),
      ),
      _ToolCard(
        title: 'General',
        glyph: AppGlyphs.settings,
        color: ToolColors.indigo,
        onTap: () => openPage(context, const GeneralPage()),
      ),
      _ToolCard(
        title: 'Core',
        glyph: AppGlyphs.cpu,
        color: ToolColors.burntOrange,
        onTap: () => openPage(context, const CorePage()),
      ),
      _ToolCard(
        title: 'Logs',
        glyph: AppGlyphs.logs,
        color: ToolColors.teal,
        onTap: () => openPage(context, const LogsPage()),
      ),
    ];

    final rows = <Widget>[];
    for (var index = 0; index < cards.length; index += 2) {
      if (rows.isNotEmpty) rows.add(const SizedBox(height: _spacing));
      rows.add(
        _gridRow(_unitHeight, [
          cards[index],
          if (index + 1 < cards.length)
            cards[index + 1]
          else
            const SizedBox.shrink(),
        ]),
      );
    }

    return BoxPage(
      title: 'Network toolbox',
      body: SingleChildScrollView(
        padding: pageBodyPaddingOf(context, top: context.contentTopPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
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
/// One page for the toolbox's own parameters: node tests, speed test mode and
/// exit detection. The general/core/log screens are cards on the toolbox itself.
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
      ],
    );
  }
}

/// A grid row of `_unitHeight`-tall cells with FlClash's gutter. The two
/// columns share the remaining width equally.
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

/// One FlClash-style toolbox card: a centred line glyph over the title, no
/// description and no background watermark. Pressing or hovering eases the
/// glyph and title to the entry's colour; the card itself stays unwashed.
class _ToolCard extends StatefulWidget {
  const _ToolCard({
    required this.title,
    required this.glyph,
    required this.color,
    required this.onTap,
  });

  final String title;
  final Glyph glyph;
  final ToolColor color;
  final VoidCallback onTap;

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
    final resolved = widget.color.resolve(scheme.brightness);
    // The colour is computed inside the listenable builder: the card's own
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

    final titleStyle = AppTextStyle.body
        .of(context, emphasized: true)
        .copyWith(color: scheme.onSurface);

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
            child: SizedBox.expand(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  animatedColor(
                    scheme.onSurfaceVariant,
                    resolved,
                    (color) => GlyphIcon(widget.glyph, size: 28, color: color),
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: animatedColor(
                      scheme.onSurface,
                      resolved,
                      (color) => Text(
                        context.tr(widget.title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: titleStyle.copyWith(color: color),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
