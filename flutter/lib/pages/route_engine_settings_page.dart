// The engine switches and rule-set status caption the Routing screen keeps
// (upstream `settings_routing.xml`, the two "common" sections). They live here,
// not in routing_page.dart, because the rule editor hosts the settings entry
// too: keeping them in the page that owns [RoutingPage] made the editor import
// the page that hosts it, one side of an import cycle. `routing_page.dart`
// re-exports this library so the historical import path keeps working.

import '../widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// The engine switches the Routing settings screen keeps: the domain
/// strategies, the rule-set mirror and ad blocking. The remote-route
/// auto-update pair went away with the profiles. They are real settings keys
/// with a real reload story, so they stay one tap from the rule list.
class RouteEngineSettingsPage extends ConsumerWidget {
  const RouteEngineSettingsPage({super.key});

  static const _domainStrategies = [
    '',
    'ipv4_only',
    'ipv6_only',
    'prefer_ipv4',
    'prefer_ipv6',
  ];
  static const _mirrors = [0, 1, 2, 3, 4, 5];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return BoxPage(
      title: 'Routing settings',
      actions: [
        restoreDefaultsAction(context, const [
          'outboundDomainStrategy',
          'domainStrategy',
          'rulesetMirror',
          'adblockEnable',
          'routeAutoUpdate',
        ]),
      ],
      children: [
        generateSection(
          items: [
            SettingChoice<String>(
              'Outbound domain strategy',
              'outboundDomainStrategy',
              options: _domainStrategies,
              text: _strategyName,
            ),
            SettingChoice<String>(
              'Domain strategy',
              'domainStrategy',
              options: _domainStrategies,
              text: _strategyName,
            ),
            SettingChoice<int>(
              'Rule set mirror',
              'rulesetMirror',
              options: _mirrors,
              text: _mirrorName,
            ),
            SettingToggle('Ad blocking', 'adblockEnable', autoRestart: true),
            // Upstream `route_auto_update`: minutes between rule-set refreshes.
            // A negative value means "refresh on start", which is the default.
            SettingNumber(
              'Rule set auto update',
              'routeAutoUpdate',
              min: -10080,
              max: 10080,
            ),
          ],
          footer: context.tr('These change how the rules resolve.'),
        ),
        const _RoutingTables(),
        const _RuleSetsStatus(),
      ],
    );
  }
}

/// The last rule-set update the kernel worker reported. The core fetches these
/// automatically after a deferred start, and the toolbar's "Update resources"
/// runs one on demand; both land here through the same `ruleSets` event, so this
/// stays a read-only caption. Hidden while the kernel is not running — with no
/// worker there is no status to show.
class _RuleSetsStatus extends ConsumerWidget {
  const _RuleSetsStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final running = ref.watch(runningProvider);
    final status = ref.watch(ruleSetsProvider);
    if (!running || status.isEmpty) return const SizedBox.shrink();
    final updated = (status['updated'] as num?)?.toInt() ?? 0;
    final error = status['error']?.toString() ?? '';
    final at = (status['at'] as num?)?.toInt() ?? 0;
    final time = at > 0 ? routeDateTime(at ~/ 1000) : '—';
    final caption = error.isEmpty
        ? '${context.tr('Rule sets updated')} · $updated · $time'
        : '${context.tr('Rule sets')}: $updated · $error';
    return Padding(
      padding: listCaptionPaddingOf(context),
      child: Text(caption, style: context.listCaptionStyle),
    );
  }
}

String _strategyName(String value) => switch (value) {
  '' => 'Automatic',
  'ipv4_only' => 'IPv4 only',
  'ipv6_only' => 'IPv6 only',
  'prefer_ipv4' => 'Prefer IPv4',
  _ => 'Prefer IPv6',
};

String _mirrorName(int value) => switch (value) {
  1 => 'jsDelivr · Cloudflare',
  2 => 'jsDelivr',
  3 => 'GitHub',
  4 => 'Cloudflare Pages',
  5 => 'Throne mirror',
  _ => 'GitHub raw',
};

/// Epoch seconds as a short local date and time, Throne's `RouteTexts.dateTime`.
String routeDateTime(int epochSeconds) {
  if (epochSeconds <= 0) return '—';
  final local = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000)
      .toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
}

/// The routing tables the library holds. Tapping one makes it the active table
/// (`current_route_id`), which the next build reads; the tables themselves are
/// edited on the routing screen.
class _RoutingTables extends ConsumerStatefulWidget {
  const _RoutingTables();

  @override
  ConsumerState<_RoutingTables> createState() => _RoutingTablesState();
}

class _RoutingTablesState extends ConsumerState<_RoutingTables> {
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

  Future<void> _select(int id) async {
    if (_busy) return;
    setState(() => _busy = true);
    final box = ref.read(boxControllerProvider);
    try {
      await box.setSetting('currentRouteId', id);
      await _load();
    } catch (error) {
      box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (_busy) return;
    final name = await showAppDialog<String>(
      context,
      child: InputDialog(
        title: context.tr('New routing table'),
        value: '',
        hintText: context.tr('Name'),
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    final box = ref.read(boxControllerProvider);
    try {
      await box.routeProfileSave(name: name.trim());
      await _load();
    } catch (error) {
      box.report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    if (_error != null) {
      return generateSection(items: [ListItem(title: Text(_error!))]);
    }
    if (list == null) {
      return generateSection(
        title: context.tr('Routing tables'),
        items: [
          ListItem(
            title: Text(context.tr('Loading')),
            trailing: const ActivityIndicator(size: 18),
          ),
        ],
      );
    }
    return generateSection(
      title: context.tr('Routing tables'),
      items: [
        for (final profile in list.profiles)
          ListItem(
            title: Text(profile.name),
            trailing: profile.id == list.current
                ? const GlyphIcon(AppGlyphs.check)
                : null,
            onTap: _busy || profile.id == list.current
                ? null
                : () => _select(profile.id),
          ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.add),
          title: Text(context.tr('New routing table')),
          onTap: _busy ? null : _create,
        ),
      ],
      footer: context.tr(
        'The active table is what the next build routes with.',
      ),
    );
  }
}
