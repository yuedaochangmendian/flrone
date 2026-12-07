import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

/// The group/outbound/rule counts for one configuration. Pure presentation:
/// it lives outside the profile panel so the panel and the configuration
/// details page can both use it without importing each other.
class ConfigurationStats extends ConsumerWidget {
  const ConfigurationStats({super.key, this.profile});
  final Json? profile;
  @override
  Widget build(BuildContext context, WidgetRef ref) => FutureBuilder<Json>(
    // A partial profile (no numeric id) has no stats to fetch: the panel shows
    // its empty state instead of throwing on the cast while it builds.
    future: switch (profile?['id']) {
      final num id => ref.read(boxControllerProvider).profileStats(id.toInt()),
      _ => null,
    },
    builder: (context, snapshot) {
      final figure = AppTextStyle.title3
          .of(context, emphasized: true)
          .toTabular
          .copyWith(letterSpacing: 0);
      final label = AppTextStyle.caption1
          .of(context)
          .copyWith(color: context.colorScheme.onSurfaceVariant);
      return LayoutBuilder(
        builder: (context, constraints) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              spacing: 16,
              children: [
                for (final (key, name) in [
                  ('groups', 'Proxy groups'),
                  ('outbounds', 'Outbounds'),
                  ('rules', 'Routing rules'),
                ])
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (snapshot.connectionState == ConnectionState.waiting)
                        SkeletonText(width: 34, style: figure)
                      else
                        Text(
                          snapshot.data?[key]?.toString() ?? '—',
                          maxLines: 1,
                          style: figure,
                        ),
                      Text(context.tr(name), maxLines: 1, style: label),
                    ],
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
