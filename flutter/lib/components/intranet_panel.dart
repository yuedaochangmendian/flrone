// Adapted from FlClash v0.9.2 intranet_ip.dart and card.dart (GPL-3.0).
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import '../pages/configuration_nodes_page.dart';
import 'shape_badge.dart';

Future<void> _copy(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) showAppBanner(context, context.tr('Copied'));
}

Future<void> _change(
  BuildContext context,
  BoxController box,
  bool enabled,
) async {
  if (!box.canSetLanProxy) return;
  if (enabled && rows(box.lan['bindings']).isEmpty) {
    final revision = box.lan['revision'];
    if (revision is! String) {
      // A partial or older LAN snapshot has no revision to key the form to;
      // refresh instead of throwing on the cast and losing the tap.
      await box.refreshLan();
      return;
    }
    await openForm(
      context,
      NewLANProxy(profileId: box.selectedConfigurationId, revision: revision),
    );
  } else {
    await box.setLanProxy(enabled);
  }
}

String _ports(BuildContext context, List<Json> bindings) {
  final values = bindings
      .where((binding) => binding['lan'] == true)
      .map((binding) => binding['port'])
      .toSet();
  return '${context.tr('Port')}: ${values.map((port) => port == 0 ? context.tr('Automatic port') : port).join(', ')}';
}

String _subtitle(
  BuildContext context, {
  required int selectedConfigurationId,
  required Json lan,
  required bool running,
  required List<String> endpoints,
}) {
  if (selectedConfigurationId == -1) return context.tr('No profile');
  if (lan['error'] != null) return context.tr('Unavailable');
  final active = running && lan['running'] == true;
  final bindings = rows(lan[active ? 'activeBindings' : 'bindings']);
  if (bindings.isEmpty) return context.tr('Add proxy listener');
  if (lan['enabled'] != true) return context.tr('Disabled');
  final ports = _ports(context, bindings);
  if (!active) return '$ports · ${context.tr('Not running')}';
  if (endpoints.isEmpty) return '$ports · ${context.tr('Unavailable')}';
  return ports;
}

class IntranetPanel extends ConsumerWidget {
  const IntranetPanel({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Narrow, one-way reads: only the fields this panel renders subscribe it to
    // controller notifications. Writes still go through the injected controller.
    final box = ref.read(boxControllerProvider);
    final addresses = ref.watch(lanAddressesProvider);
    final copy = ref.watch(lanCopyTextProvider);
    final endpoints = ref.watch(lanProxyEndpointsProvider);
    final lan = ref.watch(lanProvider);
    final remote = ref.watch(remoteProvider);
    final running = ref.watch(runningProvider);
    final selectedConfigurationId = ref.watch(selectedConfigurationIdProvider);
    final canSetLanProxy = ref.watch(canSetLanProxyProvider);
    final figure = AppTextStyle.title1
        .of(context, emphasized: true)
        .toTabular
        .copyWith(letterSpacing: 0);
    return BoxPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelTitle(
            'Intranet IP',
            AppGlyphs.devices,
            trailing: Transform.translate(
              // The 48dp tap target centres its 32dp visual, so the shift to
              // the header's edge gains the 8dp the centring took away.
              offset: const Offset(16, 0),
              // 32dp visual, 48dp tap target: the title row grows to the
              // target instead of clipping the button to its glyph.
              child: IconButton(
                tooltip: context.tr('Copy'),
                padding: EdgeInsets.zero,
                iconSize: 18,
                style: ButtonStyle.from(
                  foregroundColor: context.colorScheme.onSurfaceVariant,
                  minimumSize: const Size.square(32),
                ),
                icon: const GlyphIcon(AppGlyphs.copy, size: 18),
                onPressed: copy == null
                    ? null
                    : () {
                        final text = box.lanCopyText;
                        if (text != null) _copy(context, text);
                      },
              ),
            ),
          ),
          const SizedBox(height: 12),
          PressRegion(
            onTap: () => openForm(context, const IntranetDetails()),
            shape: AppShape.all(AppCorner.none),
            child: SizedBox(
              // F-UI-13: the address row is a tap target; 48dp is the
              // Material minimum, and the IP keeps its own size inside it.
              height:
                  (AppTextStyle.title1.leading *
                          MediaQuery.textScalerOf(context).scale(1))
                      .clamp(48.0, double.infinity),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: lan['addresses'] is! List
                    ? SkeletonText(width: 120, style: figure)
                    : addresses.isEmpty
                    ? Text(
                        context.tr('No network'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: figure.copyWith(
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      )
                    : FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          addresses.first,
                          maxLines: 1,
                          style: figure,
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (remote)
            Surface(
              color: SurfaceLevel.block.colorOf(context.colorScheme),
              shape: AppShape.lg,
              child: ListItem(
                leading: const GlyphIcon(AppGlyphs.wifi, size: 32),
                title: Text(context.tr('This device')),
                subtitle: Text(context.tr('Device network addresses')),
              ),
            )
          else
            LANProxyRow(
              value: lan['enabled'] == true,
              subtitle: _subtitle(
                context,
                selectedConfigurationId: selectedConfigurationId,
                lan: lan,
                running: running,
                endpoints: endpoints,
              ),
              onChanged: canSetLanProxy
                  ? (value) => _change(context, box, value)
                  : null,
            ),
        ],
      ),
    );
  }
}

/// FlClash's mobile switch row: an enabled cookie badge, disabled circle,
/// compact switch track, and an icon that yields space to larger text.
class LANProxyRow extends StatelessWidget {
  const LANProxyRow({
    super.key,
    required this.value,
    required this.subtitle,
    required this.onChanged,
  });
  final bool value;
  final String subtitle;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) {
    final title = context.tr('LAN proxy'), scheme = context.colorScheme;
    final style = AppTextStyle.subheadline.of(context, emphasized: true);
    return LayoutBuilder(
      builder: (context, constraints) {
        final measurement = TextPainter(
          text: TextSpan(text: title, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final showIcon =
            measurement.width <=
            constraints.maxWidth - 22 - 38 - 24 - Switch.trackWidth;
        measurement.dispose();
        return PressSurface(
          fill: SurfaceLevel.block.colorOf(scheme),
          shape: AppShape.lg,
          clipsChild: true,
          onPressed: onChanged == null ? null : () => onChanged!(!value),
          child: Padding(
            padding: EdgeInsets.fromLTRB(showIcon ? 10 : 14, 10, 12, 10),
            child: Row(
              spacing: 12,
              children: [
                if (showIcon)
                  AnimatedSwitcher(
                    duration: context.motionDuration(commonDuration),
                    child: ShapeBadge(
                      key: ValueKey(value),
                      shape: value
                          ? MaterialShapes.cookie6Sided
                          : MaterialShapes.circle,
                      color: value
                          ? scheme.primary
                          : SurfaceLevel.card.colorOf(scheme),
                      size: 38,
                      child: GlyphIcon(
                        AppGlyphs.wifi,
                        size: 19,
                        color: value
                            ? scheme.onPrimary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: style,
                      ),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.listCaptionStyle,
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: Switch.trackWidth,
                  height: Switch.trackHeight,
                  child: OverflowBox(
                    maxWidth: double.infinity,
                    maxHeight: double.infinity,
                    child: Switch(
                      value: value,
                      onChanged: onChanged,
                      semanticLabel: title,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

String _protocol(BuildContext context, Json binding) =>
    switch (binding['type']) {
      'mixed' => context.tr(
        binding['tls'] == true ? 'HTTP / SOCKS over TLS' : 'HTTP / SOCKS',
      ),
      'http' => binding['tls'] == true ? 'HTTPS' : 'HTTP',
      _ => 'SOCKS',
    };

class IntranetDetails extends ConsumerWidget {
  const IntranetDetails({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Narrow reads; the controller is used only for the write/refresh callbacks.
    final box = ref.read(boxControllerProvider);
    final addresses = ref.watch(lanAddressesProvider);
    final endpoints = ref.watch(lanProxyEndpointsProvider);
    final lan = ref.watch(lanProvider);
    final remote = ref.watch(remoteProvider);
    final running = ref.watch(runningProvider);
    final selectedConfigurationId = ref.watch(selectedConfigurationIdProvider);
    final selectedConfiguration = ref.watch(selectedProfileProvider);
    final canSetLanProxy = ref.watch(canSetLanProxyProvider);
    final lanChanging = ref.watch(lanChangingProvider);
    final active = !remote && running && lan['running'] == true;
    final bindings = rows(lan[active ? 'activeBindings' : 'bindings']);
    return BoxPage(
      title: 'Intranet IP',
      actions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Reload'),
          onPressed: lanChanging ? null : box.refreshLan,
        ),
      ],
      children: [
        generateSection(
          title: context.tr('This device'),
          items: [
            for (final address in addresses)
              ListItem(
                title: SelectableText(address),
                trailing: IconButton(
                  icon: const GlyphIcon(AppGlyphs.copy),
                  tooltip: context.tr('Copy'),
                  onPressed: () => _copy(context, address),
                ),
              ),
            if (addresses.isEmpty)
              ListItem(title: Text(context.tr('No network'))),
          ],
        ),
        if (!remote) ...[
          LANProxyRow(
            value: lan['enabled'] == true,
            subtitle: _subtitle(
              context,
              selectedConfigurationId: selectedConfigurationId,
              lan: lan,
              running: running,
              endpoints: endpoints,
            ),
            onChanged: canSetLanProxy
                ? (value) => _change(context, box, value)
                : null,
          ),
          if (lan['error'] != null)
            ErrorState(lan['error']!, retry: box.refreshLan),
          generateSection(
            title: context.tr('Local proxy listeners'),
            items: [
              if (!active) ListItem(title: Text(context.tr('Not running'))),
              for (final binding in bindings) ...[
                ListItem(
                  title: Text(
                    (binding['tag'] as String?)?.isNotEmpty == true
                        ? binding['tag'] as String
                        : _protocol(context, binding),
                  ),
                  subtitle: Text(
                    '${_protocol(context, binding)} · ${binding['port'] == 0 ? context.tr('Automatic port') : '${context.tr('Port')}: ${binding['port']}'}'
                    '${binding['authentication'] == true ? ' · ${context.tr('Authentication required')}' : ''}',
                  ),
                ),
                if (active)
                  for (final endpoint
                      in (binding['endpoints'] as List? ?? [])
                          .whereType<String>())
                    ListItem(
                      title: SelectableText(endpoint),
                      trailing: IconButton(
                        icon: const GlyphIcon(AppGlyphs.copy),
                        tooltip: context.tr('Copy'),
                        onPressed: () => _copy(context, endpoint),
                      ),
                    ),
              ],
              if (bindings.isEmpty)
                ListItem(title: Text(context.tr('No local proxy listener'))),
            ],
          ),
          if (selectedConfiguration != null)
            generateSection(
              items: [
                ListItem.open(
                  leading: const GlyphIcon(AppGlyphs.code),
                  title: Text(context.tr('Open configuration')),
                  widget: ConfigurationNodesPage(
                    profile: selectedConfiguration,
                  ),
                ),
              ],
            ),
        ],
      ],
    );
  }
}

class NewLANProxy extends ConsumerStatefulWidget {
  const NewLANProxy({
    super.key,
    required this.profileId,
    required this.revision,
  });
  final int profileId;
  final String revision;
  @override
  ConsumerState<NewLANProxy> createState() => _NewLANProxyState();
}

class _NewLANProxyState extends ConsumerState<NewLANProxy> {
  final _form = GlobalKey<FormState>();
  final _port = TextEditingController(text: '2080');
  @override
  void dispose() {
    _port.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final saved = await ref
        .read(boxControllerProvider)
        .setLanProxy(
          true,
          port: int.parse(_port.text),
          profileId: widget.profileId,
          revision: widget.revision,
        );
    if (saved && mounted) context.safeNestedPop();
  }

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Add proxy listener',
    loading: ref.watch(lanChangingProvider),
    confirmationAction: IconButtonData(
      glyph: AppGlyphs.check,
      tooltip: context.tr('Save'),
      onPressed: ref.watch(canSetLanProxyProvider) ? _save : null,
    ),
    children: [
      Form(
        key: _form,
        child: TextFormField(
          controller: _port,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: context.tr('Port')),
          validator: (value) {
            final port = int.tryParse(value ?? '');
            return port != null && port >= 1 && port <= 65535
                ? null
                : context.tr('Invalid proxy port');
          },
        ),
      ),
      const SizedBox(height: 16),
      Text(
        // The mixed inbound is a process setting, not part of a profile: every
        // configuration shares it. The old caption promised a per-profile
        // listener the host does not build.
        context.tr('Adds an HTTP and SOCKS proxy for the whole service.'),
        style: context.listCaptionStyle,
      ),
    ],
  );
}
