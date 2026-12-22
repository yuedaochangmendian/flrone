import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import 'add_configuration_page.dart';
import 'configurations_page.dart';
import 'configuration_details_page.dart';
import '../components/configuration_card.dart';
import '../components/configuration_stats.dart';

class ConfigurationPanel extends ConsumerStatefulWidget {
  const ConfigurationPanel({super.key});
  @override
  ConsumerState<ConfigurationPanel> createState() => _ConfigurationPanelState();
}

class _ConfigurationPanelState extends ConsumerState<ConfigurationPanel> {
  bool _updating = false;
  @override
  Widget build(BuildContext context) {
    // Mixed read/write: all reads go through the narrow providers; the one
    // write (configurationUpdate) still goes through the controller.
    final box = ref.read(boxControllerProvider);
    final remote = ref.watch(remoteProvider);
    final profile = remote ? null : ref.watch(selectedProfileProvider);
    // The selected configuration's display name comes from the single selection
    // source; the full row is still read for fields the panel also renders.
    final configurationName = ref.watch(selectionProvider).configurationName;
    final name = remote
        ? context.tr('Remote configuration')
        : configurationName;
    final profiles = ref.watch(configurationsProvider);
    final transitioning = ref.watch(transitioningProvider);
    final label = AppTextStyle.caption1
        .of(context)
        .copyWith(color: context.colorScheme.onSurfaceVariant);
    return BoxPanel(
      onTap: () => remote
          ? openForm(context, const ConfigurationDetailsPage())
          : profile == null
          ? openForm(context, const AddConfigurationPage())
          : openForm(context, ConfigurationDetailsPage(profile: profile)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelTitle(
            'Profile',
            AppGlyphs.profiles,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (profile?['remote'] == true)
                  // F-UI-02: 26dp visual, the theme's 48dp tap target. The
                  // SizedBox this button used to sit in gave it a tight 26dp
                  // constraint, so the tap target Prism lays out around the
                  // glyph was clamped back to the visual. The spinner keeps the
                  // same footprint, so starting an update does not jump the row.
                  _updating
                      ? const SizedBox.square(
                          dimension: 48,
                          child: Center(child: ActivityIndicator(size: 18)),
                        )
                      : IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 18,
                          tooltip: context.tr('Update'),
                          style: ButtonStyle.from(
                            minimumSize: const Size.square(26),
                          ),
                          icon: const GlyphIcon(AppGlyphs.sync, size: 18),
                          onPressed: () async {
                            setState(() => _updating = true);
                            try {
                              await box.configurationUpdate(profile!['id']);
                            } catch (error) {
                              box.report(error);
                            } finally {
                              if (mounted) setState(() => _updating = false);
                            }
                          },
                        ),
                const GlyphIcon(AppGlyphs.chevronForward, size: 18),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Flexible(
                child: EmojiText(
                  name?.toString() ?? context.tr('Add profile'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.headline.of(context, emphasized: true),
                ),
              ),
              if (!remote && profiles.length > 1)
                // F-UI-02: 32dp visual with the theme's 48dp tap target (see
                // the update button above).
                IconButton(
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  tooltip: context.tr('Switch profile'),
                  style: ButtonStyle.from(minimumSize: const Size.square(32)),
                  icon: const GlyphIcon(AppGlyphs.swap, size: 18),
                  onPressed: transitioning
                      ? null
                      : () => openForm(
                          context,
                          const ConfigurationsPage(picker: true),
                        ),
                ),
            ],
          ),
          if (profile != null || remote) ...[
            Row(
              spacing: 12,
              children: [
                Expanded(
                  child: profile == null
                      ? const SizedBox.shrink()
                      : ConfigurationUpdateTime(
                          milliseconds: (profile['updatedAt'] as num?)?.toInt(),
                          style: label,
                          showLabel: true,
                        ),
                ),
                Text(
                  context.tr(
                    remote || profile?['remote'] == true ? 'Remote' : 'Local',
                  ),
                  style: label,
                ),
              ],
            ),
            const SizedBox(height: 14),
            ConfigurationStats(profile: profile),
          ],
        ],
      ),
    );
  }
}
