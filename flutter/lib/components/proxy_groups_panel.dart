import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import '../pages/proxies_page.dart';
import 'shape_badge.dart';
import 'dashboard_chip.dart';

class ProxyGroupsPanel extends ConsumerWidget {
  const ProxyGroupsPanel({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // This panel renders group tags/counts and the timeout chip, never a
    // test-session field. Both providers are state-aspect scoped, so a ~200 ms
    // session relay does not rebuild these rows; deliberately no
    // `testSessionProvider` watch here (the per-node phases live on the
    // Proxies page, which now watches `proxyTestSessionViewProvider`).
    final groups = ref.watch(groupsProvider);
    final running = ref.watch(runningProvider);
    // `timeouts` comes with the group counts: the panel used to walk every node row for it, and
    // the catalog is counts-only until the Proxies screen asks for the rows.
    final timeouts = groups.fold<int>(
      0,
      (sum, group) => sum + ((group['timeouts'] as num?)?.toInt() ?? 0),
    );
    return BoxPanel(
      onTap: groups.isEmpty
          ? null
          : () => openForm(context, const ProxiesPage()),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelTitle(
            'Proxy groups',
            AppGlyphs.layers,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (timeouts > 0)
                  DashboardChip(
                    label: '${context.tr('Timeout')} $timeouts',
                    tone: DashboardChipTone.warn,
                  ),
                if (groups.isNotEmpty)
                  const GlyphIcon(AppGlyphs.chevronForward, size: 18),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
              child: Column(
                spacing: 6,
                children: [
                  ShapeBadge(
                    shape: MaterialShapes.cookie9Sided,
                    color: SurfaceLevel.block.colorOf(context.colorScheme),
                    size: 64,
                    child: GlyphIcon(
                      AppGlyphs.layers,
                      size: 26,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    context.tr(
                      running
                          ? 'No proxy groups in this configuration'
                          : 'Start the service to view proxy groups',
                    ),
                    textAlign: TextAlign.center,
                    style: AppTextStyle.subheadline.of(
                      context,
                      emphasized: true,
                    ),
                  ),
                ],
              ),
            )
          else
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${groups.length}',
                          style: AppTextStyle.display
                              .of(context, emphasized: true)
                              .toTabular
                              .copyWith(letterSpacing: 0),
                        ),
                        TextSpan(
                          text: ' ${context.tr('Groups')}',
                          style: AppTextStyle.subheadline
                              .of(context)
                              .copyWith(
                                color: context.colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                  ),
                ),
                _GroupIconStack(groups: groups),
              ],
            ),
        ],
      ),
    );
  }
}

class _GroupIconStack extends StatelessWidget {
  const _GroupIconStack({required this.groups});
  final List<Json> groups;
  @override
  Widget build(BuildContext context) {
    final shown = groups.take(4).toList(),
        rest = groups.length - groups.take(4).length;
    final count = shown.length + (rest > 0 ? 1 : 0);
    final colors = context.colorScheme;
    return SizedBox(
      width: count * 40 - (count - 1) * 8,
      height: 40,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (index, group) in shown.indexed)
            PositionedDirectional(
              start: index * 32,
              child: Container(
                width: 40,
                height: 40,
                padding: const EdgeInsets.all(6),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.inset.colorOf(colors),
                  shape: AppShape.md.copyWith(
                    side: BorderSide(
                      color: SurfaceLevel.card.colorOf(colors),
                      width: 3,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  ),
                ),
                child: Center(
                  child: EmojiText(
                    group['tag']
                        .toString()
                        .characters
                        .take(2)
                        .toString()
                        .toUpperCase(),
                    maxLines: 1,
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          if (rest > 0)
            PositionedDirectional(
              start: shown.length * 32,
              child: Container(
                width: 40,
                height: 40,
                decoration: ShapeDecoration(
                  color: SurfaceLevel.block.colorOf(colors),
                  shape: AppShape.md.copyWith(
                    side: BorderSide(
                      color: SurfaceLevel.card.colorOf(colors),
                      width: 3,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  ),
                ),
                child: Center(
                  child: Text(
                    '+$rest',
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .toTabular
                        .copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
