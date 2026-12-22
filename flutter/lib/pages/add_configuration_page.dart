import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import 'configuration_actions.dart';
import 'configuration_form.dart';
import 'configurations_page.dart';
import 'protocol_form_page.dart';

class AddConfigurationPage extends ConsumerStatefulWidget {
  const AddConfigurationPage({super.key});
  @override
  ConsumerState<AddConfigurationPage> createState() =>
      _AddConfigurationPageState();
}

class _AddConfigurationPageState extends ConsumerState<AddConfigurationPage> {
  bool _loading = false;
  Future<void> _import(String source) async {
    if (_loading) return;
    setState(() => _loading = true);
    var singleNode = false;
    try {
      // A single imported node lands in the hidden single-node container, which
      // neither this sheet nor the profile grid lists. This sheet is not the
      // configurations screen, so it cannot switch that screen's page itself;
      // the callback is how the import says it ended in the node container.
      await importProfileFromSource(
        context,
        ref.read(boxControllerProvider),
        source,
        onNodeImported: () => singleNode = true,
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (!singleNode || !mounted) return;
    // End on the node page — the same place the typed create below ends — so
    // the import is visible instead of a silent no-op.
    await openForm(context, const ConfigurationsPage(nodes: true));
  }

  Future<void> _createNode(String type) async {
    if (_loading) return;
    setState(() => _loading = true);
    Json? info;
    try {
      info = json(await ref.read(boxControllerProvider).createNode(type));
    } catch (error) {
      if (mounted) ref.read(boxControllerProvider).report(error);
    } finally {
      // The draft is all this sheet was waiting for; release it before the form
      // opens, or the sheet keeps its loading spinner behind every page.
      if (mounted) setState(() => _loading = false);
    }
    if (info == null || !mounted) return;
    final saved = await openForm<bool>(
      context,
      ProtocolFormPage(id: 0, draft: info),
    );
    if (saved != true || !mounted) return;
    // The node lands in the hidden single-node container, which this sheet never
    // lists. End on the node page — the same place the two other create paths
    // end — so a successful create is visible instead of a silent no-op.
    await openForm(context, const ConfigurationsPage(nodes: true));
  }

  Future<void> _pickNode() async {
    if (_loading) return;
    final type = await showOptionSheet<String>(
      context: context,
      title: context.tr('New node'),
      options: [
        for (final (type, label) in visibleManualProtocols) (type, label),
      ],
    );
    if (type == null || !mounted) return;
    await _createNode(type);
  }

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Add profile',
    loading: _loading,
    children: [
      generateSection(
        items: [
          ListItem.open(
            leading: const GlyphIcon(AppGlyphs.link),
            title: Text(context.tr('Import from URL')),
            widget: const ConfigurationForm(
              initial: {'url': '', 'remote': true},
            ),
            forceFull: false,
          ),
          for (final item in [
            ('File', AppGlyphs.profiles),
            ('Clipboard', AppGlyphs.copy),
            ('Scan QR code', AppGlyphs.qrCode),
          ])
            ListItem(
              leading: GlyphIcon(item.$2),
              title: Text(context.tr(item.$1)),
              onTap: _loading ? null : () => _import(item.$1),
            ),
          ListItem(
            leading: const GlyphIcon(AppGlyphs.add),
            title: Text(context.tr('New node')),
            onTap: _loading ? null : _pickNode,
          ),
          ListItem.open(
            leading: const GlyphIcon(AppGlyphs.add),
            title: Text(context.tr('New profile')),
            widget: const ConfigurationForm(initial: {'content': '{}'}),
            forceFull: false,
          ),
        ],
        footer: context.tr(
          'This URL must serve a sing-box JSON configuration.',
        ),
      ),
    ],
  );
}
