import 'package:flutter/services.dart';

import '../common/build_flavor.dart';
import '../widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import 'configuration_form.dart';
import 'protocol_form_page.dart';
import 'scan_page.dart';

// libbox remote_profile.go stores the display name in the URL fragment.
String remoteConfigurationLink(Json profile) => Uri(
  scheme: 'sing-box',
  host: 'import-remote-profile',
  queryParameters: {'url': profile['url'].toString()},
  fragment: profile['name'].toString(),
).toString();

// The typed-form protocols the manual "New node" flow can start from, in the native editor's order.
const manualProtocols = <(String, String)>[
  ('chain', 'Chain Proxy'),
  ('shadowsocks', 'Shadowsocks'),
  ('vmess', 'VMess'),
  ('vless', 'VLESS'),
  ('trojan', 'Trojan'),
  ('hysteria', 'Hysteria'),
  ('tuic', 'TUIC'),
  ('anytls', 'AnyTLS'),
  ('shadowtls', 'ShadowTLS'),
  ('socks', 'Socks'),
  ('http', 'HTTP'),
  ('ssh', 'SSH'),
  ('snell', 'Snell'),
  ('naive', 'Naive'),
  ('direct', 'Direct'),
];

/// [manualProtocols] minus the protocols the lite kernel is built without.
List<(String, String)> get visibleManualProtocols => isLiteBuild
    ? manualProtocols.where((p) => !liteHiddenProtocols.contains(p.$1)).toList()
    : manualProtocols;

Future<void> importProfileFromSource(
  BuildContext context,
  BoxController box,
  String source, {
  VoidCallback? onNodeImported,
}) async {
  final emptyClipboard = context.tr('Empty clipboard');
  try {
    Json? data;
    switch (source) {
      case 'File':
        final result = await box.configurationImportFile();
        if (result != null) data = json(result);
      case 'Clipboard':
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text
            ?.trim();
        if (text == null || text.isEmpty) throw StateError(emptyClipboard);
        data = await decodeImport(box, text);
      case 'Scan QR code':
        data = await openPage<Json>(context, const ScanPage());
    }
    if (data != null && context.mounted) {
      await openForm(
        context,
        ConfigurationForm(initial: data, onNodeImported: onNodeImported),
      );
    }
  } catch (error) {
    box.report(error);
  }
}

class AddConfigurationMenu extends ConsumerStatefulWidget {
  const AddConfigurationMenu({
    super.key,
    required this.builder,
    this.onNodeImported,
  });
  final Widget Function(PopupOpen open) builder;

  /// A single node was imported from this menu; see [ConfigurationForm.onNodeImported].
  final VoidCallback? onNodeImported;

  @override
  ConsumerState<AddConfigurationMenu> createState() =>
      _AddConfigurationMenuState();
}

class _AddConfigurationMenuState extends ConsumerState<AddConfigurationMenu> {
  bool _busy = false;
  Future<void> _import(String source) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await importProfileFromSource(
        context,
        ref.read(boxControllerProvider),
        source,
        onNodeImported: widget.onNodeImported,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createNode(String type) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // A fresh node of the chosen protocol, opened straight into the typed form.
      final info = json(await ref.read(boxControllerProvider).createNode(type));
      final saved = mounted
          ? await openForm<bool>(context, ProtocolFormPage(id: 0, draft: info))
          : null;
      if (saved == true) widget.onNodeImported?.call();
    } catch (error) {
      if (mounted) ref.read(boxControllerProvider).report(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AbsorbPointer(
    absorbing: _busy,
    child: PopupAnchor(
      targetBuilder: widget.builder,
      popupBuilder: (_) => PopupMenu(
        items: [
          PopupMenuItem(
            glyph: AppGlyphs.qrCode,
            label: context.tr('Scan QR code'),
            onPressed: () => _import('Scan QR code'),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.importFile,
            label: context.tr('File'),
            onPressed: () => _import('File'),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.cloudDownload,
            label: context.tr('Import from URL'),
            onPressed: () => openForm(
              context,
              const ConfigurationForm(initial: {'url': '', 'remote': true}),
            ),
          ),
          PopupMenuItem(
            glyph: AppGlyphs.copy,
            label: context.tr('Clipboard'),
            onPressed: () => _import('Clipboard'),
          ),
          PopupMenuItem(
            section: const PopupMenuSection(),
            glyph: AppGlyphs.add,
            label: context.tr('New node'),
            subItems: [
              for (final (type, label) in visibleManualProtocols)
                PopupMenuItem(label: label, onPressed: () => _createNode(type)),
            ],
          ),
          PopupMenuItem(
            glyph: AppGlyphs.customize,
            label: context.tr('New profile'),
            onPressed: () => openForm(
              context,
              const ConfigurationForm(initial: {'content': '{}'}),
            ),
          ),
        ],
      ),
    ),
  );
}

/// The node page's add menu: paste a link to import, or start a typed node in
/// the selected profile. Both paths end in the typed form (or the row list),
/// so nothing is written before the user has seen what was parsed.
class AddNodeMenu extends ConsumerStatefulWidget {
  const AddNodeMenu({
    super.key,
    required this.builder,
    required this.onImport,
    required this.onCreate,
  });
  final Widget Function(PopupOpen open) builder;
  final Future<void> Function() onImport;
  final Future<void> Function(String type) onCreate;
  @override
  ConsumerState<AddNodeMenu> createState() => _AddNodeMenuState();
}

class _AddNodeMenuState extends ConsumerState<AddNodeMenu> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AbsorbPointer(
    absorbing: _busy,
    child: PopupAnchor(
      targetBuilder: widget.builder,
      popupBuilder: (_) => PopupMenu(
        items: [
          PopupMenuItem(
            glyph: AppGlyphs.paste,
            label: context.tr('Import from clipboard'),
            onPressed: () => _run(widget.onImport),
          ),
          PopupMenuItem(
            section: const PopupMenuSection(),
            glyph: AppGlyphs.add,
            label: context.tr('New node'),
            subItems: [
              for (final (type, label) in visibleManualProtocols)
                PopupMenuItem(
                  label: label,
                  onPressed: () => _run(() => widget.onCreate(type)),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}
