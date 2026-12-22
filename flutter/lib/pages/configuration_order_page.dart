import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

class ConfigurationOrderPage extends ConsumerStatefulWidget {
  const ConfigurationOrderPage({super.key});
  @override
  ConsumerState<ConfigurationOrderPage> createState() =>
      _ConfigurationOrderPageState();
}

class _ConfigurationOrderPageState
    extends ConsumerState<ConfigurationOrderPage> {
  List<Json>? _profiles;
  bool _saving = false;
  Widget _item(int index) => ReorderableDelayedDragStartListener(
    key: ValueKey(_profiles![index]['id']),
    index: index,
    child: ItemPositionProvider(
      position: ItemPosition.get(index, _profiles!.length),
      child: DecorationListItem(
        contentPadding: const EdgeInsets.only(left: 16),
        title: Text(_profiles![index]['name'].toString()),
        trailing: SortHandle(index: index),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final box = ref.read(boxControllerProvider);
    final profiles = ref.watch(configurationsProvider);
    _profiles ??= List.of(profiles);
    return Scaffold(
      title: context.tr('Reorder'),
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        isLoading: _saving,
        onPressed: _saving
            ? null
            : () async {
                setState(() => _saving = true);
                final saved = await box.configurationReorder(
                  _profiles!.map((p) => p['id']).toList(),
                );
                if (!context.mounted) return;
                if (saved) {
                  context.safeNestedPop();
                } else {
                  setState(() => _saving = false);
                }
              },
      ),
      body: AbsorbPointer(
        absorbing: _saving,
        child: PrismReorderableListView(
          padding: EdgeInsets.fromLTRB(
            16,
            context.contentTopPadding,
            16,
            32 + context.bottomInset,
          ),
          itemCount: _profiles!.length,
          proxyDecorator: (child, index, animation) =>
              commonProxyDecorator(_item(index), index, animation),
          onReorderItem: (old, next) =>
              setState(() => _profiles!.insert(next, _profiles!.removeAt(old))),
          itemBuilder: (_, index) => _item(index),
        ),
      ),
    );
  }
}
