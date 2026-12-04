import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/box_providers.dart';
import '../../widgets.dart';
import 'connectivity_avatar.dart';
import 'connectivity_page.dart';
import '../../services/connectivity_store.dart';
import '../../components/dashboard_chip.dart';

/// The dashboard's service-status card, in FlClash's layout: a header with the verdict and a
/// refresh button, then a two-column grid of the pinned services. Each cell carries the
/// service's own artwork, its name and its latest result (latency, or the limited/failed label).
///
/// The grid is deliberately not wrapped in one big `AnimatedBuilder`: every cell subscribes to
/// its own [ConnectivityStore.resultListenable], so a probe landing for one service repaints
/// only that cell. Only the small header (verdict + refresh spinner) listens to the store.
class ConnectivityPanel extends ConsumerStatefulWidget {
  const ConnectivityPanel({super.key});

  /// Test hook: how many times each cell's result builder ran. A result update
  /// must bump only the changed service's counter, proving the grid repaints
  /// per cell rather than as one panel.
  @visibleForTesting
  static final Map<String, int> debugCellBuilds = <String, int>{};

  @override
  ConsumerState<ConnectivityPanel> createState() => _ConnectivityPanelState();
}

class _ConnectivityPanelState extends ConsumerState<ConnectivityPanel> {
  static const _defaultPinned = ['openai', 'cloudflare', 'ehentai'];

  /// Two columns, two rows: what the card can show without turning into the full page.
  static const _maxPinned = 4;

  /// The pinned set the card last asked to warm, so moving between pages/re-builds
  /// does not re-issue `ensureFresh` for the same ids.
  String? _warmedSignature;

  List<ConnectivityService> _pinned(Json prefs) {
    final saved = (prefs['connectivityPinned'] as List?)
        ?.whereType<String>()
        .map(connectivityService)
        .whereType<ConnectivityService>()
        .toList();
    final list = (saved == null || saved.isEmpty)
        ? _defaultPinned
              .map(connectivityService)
              .whereType<ConnectivityService>()
              .toList()
        : saved;
    return list.take(_maxPinned).toList();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // When the card becomes visible, top up only the pinned services whose result
    // is missing or past the TTL. `ensureFresh` is a no-op for fresh rows, so a
    // rebuild never becomes a probe storm.
    final services = _pinned(ref.read(preferencesProvider));
    final signature = services.map((service) => service.id).join(',');
    if (signature == _warmedSignature) return;
    _warmedSignature = signature;
    final store = ref.read(connectivityStoreProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      store.ensureFresh(ids: services.map((service) => service.id));
    });
  }

  @override
  Widget build(BuildContext context) {
    // Plain provider: watching it yields the stable instance. Rebuilds come from
    // the header's AnimatedBuilder and each cell's ValueListenableBuilder below.
    final store = ref.watch(connectivityStoreProvider);
    final prefs = ref.watch(preferencesProvider);
    final services = _pinned(prefs);
    return BoxPanel(
      onTap: () => openPage(context, const ConnectivityPage()),
      radius: AppCorner.lg,
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedBuilder(
            animation: store,
            builder: (context, _) => _Header(store: store, services: services),
          ),
          const SizedBox(height: 12),
          _ServiceGrid(services: services, store: store),
        ],
      ),
    );
  }
}

/// Verdict chip + refresh button. Small enough to rebuild with the store; the
/// grid below is not part of this subtree.
class _Header extends StatelessWidget {
  const _Header({required this.store, required this.services});

  final ConnectivityStore store;
  final List<ConnectivityService> services;

  @override
  Widget build(BuildContext context) {
    final results = <String, ConnectivityResult?>{
      for (final service in services) service.id: store.results[service.id],
    };
    final ready = results.values
        .whereType<ConnectivityResult>()
        .where(
          (result) =>
              result.status != ConnectivityStatus.unknown &&
              result.status != ConnectivityStatus.testing,
        )
        .toList();
    final problems = ready
        .where((result) => result.status != ConnectivityStatus.completed)
        .length;
    final verdict = problems > 0
        ? DashboardChip(
            label: '$problems ${context.tr('checks failed')}',
            tone: DashboardChipTone.warn,
          )
        : services.isNotEmpty && ready.length == services.length
        ? DashboardChip(
            label: context.tr('All available'),
            tone: DashboardChipTone.ok,
          )
        : null;
    return PanelTitle(
      'Service status',
      AppGlyphs.verified,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          ?verdict,
          // 32dp visual, 48dp tap target: the title row grows to the
          // target rather than squeezing the button into 26dp.
          IconButton(
            tooltip: context.tr('Refresh'),
            padding: EdgeInsets.zero,
            iconSize: 19,
            style: ButtonStyle.from(minimumSize: const Size.square(32)),
            icon: store.running
                ? const ActivityIndicator(size: 16)
                : const GlyphIcon(AppGlyphs.refresh, size: 19),
            onPressed: store.running
                ? null
                : () => store.runAll(
                    ids: services.map((service) => service.id).toList(),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ServiceGrid extends StatelessWidget {
  const _ServiceGrid({required this.services, required this.store});

  final List<ConnectivityService> services;
  final ConnectivityStore store;

  @override
  Widget build(BuildContext context) {
    const gap = 8.0;
    return Column(
      spacing: gap,
      children: [
        for (var start = 0; start < services.length; start += 2)
          Row(
            spacing: gap,
            children: [
              for (final service in services.skip(start).take(2))
                Expanded(
                  child: _ServiceCell(
                    service: service,
                    listenable: store.resultListenable(service.id),
                  ),
                ),
              // An odd last row keeps its cell at half width, like the grid above it.
              if (start + 1 >= services.length)
                const Expanded(child: SizedBox.shrink()),
            ],
          ),
      ],
    );
  }
}

class _ServiceCell extends StatelessWidget {
  const _ServiceCell({required this.service, required this.listenable});

  final ConnectivityService service;
  final ValueListenable<ConnectivityResult> listenable;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ConnectivityResult>(
      valueListenable: listenable,
      builder: (context, result, _) {
        ConnectivityPanel.debugCellBuilds.update(
          service.id,
          (count) => count + 1,
          ifAbsent: () => 1,
        );
        final value = result;
        final (label, color) = switch (value.status) {
          ConnectivityStatus.completed => (
            value.latencyMs > 0
                ? '${value.latencyMs} ms'
                : context.tr('Completed'),
            context.colorScheme.onSurfaceVariant,
          ),
          ConnectivityStatus.limited => (
            context.tr('Limited'),
            context.colorScheme.warning,
          ),
          ConnectivityStatus.flagged => (
            context.tr('Flagged'),
            context.colorScheme.warning,
          ),
          ConnectivityStatus.blocked => (
            context.tr('Not unlocked'),
            context.colorScheme.error,
          ),
          ConnectivityStatus.failed => (
            context.tr('Failed'),
            context.colorScheme.error,
          ),
          ConnectivityStatus.testing => ('…', context.colorScheme.primary),
          ConnectivityStatus.unknown => (
            '—',
            context.colorScheme.onSurfaceVariant,
          ),
        };
        return Tooltip(
          message: '${service.name}\n$label',
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: ShapeDecoration(
              color: SurfaceLevel.block.colorOf(context.colorScheme),
              shape: AppShape.all(AppCorner.md),
            ),
            child: Row(
              spacing: 8,
              children: [
                ConnectivityAvatar(service: service, size: 24),
                Expanded(
                  child: Text(
                    service.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurface),
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  maxLines: 1,
                  style: AppTextStyle.caption1
                      .of(context, emphasized: true)
                      .toTabular
                      .copyWith(color: color),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
