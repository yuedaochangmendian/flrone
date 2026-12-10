import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import 'status_panel.dart' show RuntimeValue;

/// The dashboard's second status card (FlClash v0.9.6): what the running
/// session is — its elapsed time, the selected configuration and the outbound
/// mode. The first status card owns the exit probe and the start/stop control;
/// this one answers "what is running right now" without a second probe.
class SessionPanel extends ConsumerWidget {
  const SessionPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final box = ref.read(boxControllerProvider);
    final dashboard = ref.watch(dashboardProvider);
    final running = ref.watch(runningProvider);
    final startedAt = running
        ? (dashboard['startedAt'] as num?)?.toInt()
        : null;
    final mode = running
        ? (dashboard['mode']?.toString().toLowerCase() ?? 'rule')
        : '';
    final modeLabel = switch (mode) {
      'global' => context.tr('Global'),
      'direct' => context.tr('Direct'),
      'rule' => context.tr('Rule'),
      _ => context.tr('Not set'),
    };
    final label = AppTextStyle.caption1
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    final value = AppTextStyle.body.of(context, emphasized: true);
    Widget row(String title, Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(context.tr(title), style: label)),
          const SizedBox(width: 12),
          Flexible(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: DefaultTextStyle.merge(style: value, child: child),
            ),
          ),
        ],
      ),
    );
    return BoxPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelTitle('Session', AppGlyphs.clock),
          const SizedBox(height: 8),
          row(
            'Run time',
            // The status card already says "Not running"; a second copy here
            // would read as a different fact (and duplicate the semantics).
            running
                ? RuntimeValue(uptime: box.kernel.uptime, startedAt: startedAt)
                : Text('—', style: value),
          ),
          row('Outbound mode', Text(modeLabel)),
        ],
      ),
    );
  }
}
