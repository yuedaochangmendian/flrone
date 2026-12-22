import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../theme_settings.dart';
import '../widgets.dart';
import '../components/palette.dart';
import '../components/theme_preview.dart';

class CustomColorPage extends ConsumerStatefulWidget {
  const CustomColorPage({super.key, required this.initial});
  final Color initial;
  @override
  ConsumerState<CustomColorPage> createState() => _CustomColorPageState();
}

class _CustomColorPageState extends ConsumerState<CustomColorPage> {
  late final _color = ValueNotifier(widget.initial);
  @override
  void dispose() {
    _color.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Custom color',
    confirmationAction: IconButtonData(
      glyph: AppGlyphs.check,
      tooltip: context.tr('Save'),
      onPressed: () => context.safeNestedPop(_color.value.toARGB32()),
    ),
    children: [
      ValueListenableBuilder(
        valueListenable: _color,
        builder: (context, color, _) => Container(
          padding: const EdgeInsets.all(12),
          decoration: ShapeDecoration(
            color: context.raisedSurfaceLevel.colorOf(context.colorScheme),
            shape: AppShape.xl,
          ),
          child: Row(
            spacing: 12,
            children: [
              for (final brightness in Brightness.values)
                SizedBox(
                  width: 48,
                  height: 72,
                  child: ClipRSuperellipse(
                    borderRadius: AppRadius.sm,
                    child: MiniScreen(
                      colorScheme: appColorScheme(
                        ref.read(boxControllerProvider),
                        brightness,
                        color: color,
                      ),
                      floatingBar: true,
                    ),
                  ),
                ),
              Expanded(
                child: HexColorField(
                  color: color,
                  onChanged: (v) => _color.value = v,
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 16),
      Palette(controller: _color),
    ],
  );
}
