import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

/// A running-service banner for the configuration editor and details pages.
///
/// The core keeps using the configuration it loaded at startup, so while the
/// service runs a saved document on disk no longer matches what the process is
/// doing. This notice makes that visible at the top of both pages without
/// blocking editing; it disappears entirely when the service is stopped, where
/// there is nothing stale to warn about.
class ConfigRestartNotice extends ConsumerWidget {
  const ConfigRestartNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final running = ref.watch(runningProvider);
    // The core reads its configuration once at start: only a running service
    // holds a stale copy of a saved document.
    if (!running) return const SizedBox.shrink();
    final colors = context.colorScheme;
    return Container(
      width: double.infinity,
      color: colors.warningContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          GlyphIcon(
            AppGlyphs.warning,
            size: 18,
            color: colors.onWarningContainer,
          ),
          Expanded(
            child: Text(
              context.tr(
                'The running service still uses the old configuration. Restart or reselect the service to apply changes.',
              ),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: colors.onWarningContainer),
            ),
          ),
        ],
      ),
    );
  }
}
