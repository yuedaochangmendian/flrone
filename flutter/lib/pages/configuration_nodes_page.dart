import '../widgets.dart';
import 'configuration_editor.dart';
import 'configuration_node_store.dart';
import 'routing_page.dart';
import 'settings_pages.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// The group's configuration is its node list and nothing else. DNS, routing rules and log
/// settings are app settings — the same split Throne keeps — so the page shows the nodes and
/// points at the app pages that own everything else.
class ConfigurationNodesPage extends ConsumerStatefulWidget {
  const ConfigurationNodesPage({
    super.key,
    this.profile,
    this.openProfilesPicker,
  });

  final Json? profile;

  /// Opens the profile picker when there is no profile to show. Injected by
  /// the callers that can reach the profiles page (the details page and the
  /// dashboard panel) so this page does not import `configurations.dart` — that
  /// import was one side of an import cycle. Null hides the picker action, so a
  /// caller that only ever passes a profile keeps the old screen.
  final void Function(BuildContext context)? openProfilesPicker;

  @override
  ConsumerState<ConfigurationNodesPage> createState() =>
      _ConfigurationNodesPageState();
}

class _ConfigurationNodesPageState
    extends ConsumerState<ConfigurationNodesPage> {
  ConfigurationNodeStore? _store;
  int _boundProfileId = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(covariant ConfigurationNodesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldId = (oldWidget.profile?['id'] as num?)?.toInt() ?? 0;
    final newId = (widget.profile?['id'] as num?)?.toInt() ?? 0;
    // A reused instance (a nested page rebuilt with another profile) must not
    // keep showing the previous profile's nodes.
    if (oldId != newId) _bind();
  }

  /// Points the store at the current profile, dropping and rebuilding it when the
  /// profile id changes or the session is (or has become) remote.
  void _bind() {
    final box = ref.read(boxControllerProvider);
    final profile = widget.profile ?? box.selectedConfiguration;
    final id = (profile?['id'] as num?)?.toInt() ?? 0;
    final wantStore = profile != null && !box.remote;
    if (_store != null && (_boundProfileId != id || !wantStore)) {
      _store!.dispose();
      _store = null;
    }
    if (_store == null && profile != null && !box.remote) {
      _store = ConfigurationNodeStore(box, profile);
      _store!.load();
    }
    _boundProfileId = wantStore ? id : 0;
  }

  @override
  void dispose() {
    _store?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remote = ref.watch(remoteProvider);
    // A remote session has no local profile to edit: never show a stale store.
    final store = remote ? null : _store;
    if (store == null) {
      return Scaffold(
        title: context.tr('Advanced configuration'),
        body: NullStatus(
          label: context.tr(
            remote
                ? 'Disconnect remote session to edit local profiles'
                : 'No profile',
          ),
          illustration: NullStatusIllustration.profile,
          action: remote || widget.openProfilesPicker == null
              ? null
              : TonalButton(
                  size: TonalButtonSize.bar,
                  glyph: AppGlyphs.profiles,
                  label: context.tr('Profiles'),
                  onPressed: () => widget.openProfilesPicker!(context),
                ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (!store.ready) {
          return Scaffold(
            title: context.tr('Advanced configuration'),
            body: store.error == null
                ? const Center(child: ActivityIndicator.page())
                : ErrorState(store.error!, retry: store.load),
          );
        }
        final nodes = store.entries(const ['nodes']);
        return BoxPage(
          title: 'Advanced configuration',
          actions: [
            IconButtonData(
              glyph: AppGlyphs.refresh,
              tooltip: context.tr('Reload'),
              onPressed: store.loading ? null : store.load,
            ),
          ],
          children: [
            if (store.error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Semantics(
                  liveRegion: true,
                  child: SelectableText(
                    store.error!,
                    style: TextStyle(color: context.colorScheme.error),
                  ),
                ),
              ),
            generateSection(
              title: context.tr('Nodes'),
              items: [
                if (nodes.isEmpty)
                  ListItem(title: Text(context.tr('No results')))
                else
                  for (final node in nodes)
                    ListItem(
                      title: Text(node['tag']?.toString() ?? ''),
                      subtitle: Text(node['type']?.toString() ?? ''),
                      trailing: ((node['delay'] as num?)?.toInt() ?? 0) > 0
                          ? Text('${node['delay']}ms')
                          : null,
                    ),
              ],
              footer: context.tr(
                'This configuration carries only its node list; membership is edited on the Proxies screen.',
              ),
            ),
            generateSection(
              title: context.tr('App settings'),
              items: [
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.dns),
                  title: Text(context.tr('DNS')),
                  widget: const DnsPage(),
                ),
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.rules),
                  title: Text(context.tr('Routing')),
                  widget: const RoutingPage(),
                ),
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.customize),
                  title: Text(context.tr('Core')),
                  widget: const CorePage(),
                ),
              ],
              footer: context.tr(
                'DNS, routing rules and log settings are app settings, as in Throne.',
              ),
            ),
            generateSection(
              items: [
                ListItem(
                  leading: const GlyphIcon(AppGlyphs.code),
                  title: Text(context.tr('Open configuration')),
                  trailing: const GlyphIcon(AppGlyphs.chevronForward),
                  onTap: () async {
                    await openPage(
                      context,
                      ConfigurationEditor(profile: store.profile),
                    );
                    await store.load();
                  },
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
