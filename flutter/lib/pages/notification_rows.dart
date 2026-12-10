// The notification rows upstream groups under Appearance
// (`settings_appearance.xml`). They live in their own library so the Appearance
// page and the settings entry list can both reach them without importing each
// other — that import was one side of a cycle.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';

/// A permission-aware row: shows whether the OS allows notifications and opens the
/// system notification settings when the user needs to re-enable them.
class NotificationPermissionRow extends ConsumerStatefulWidget {
  const NotificationPermissionRow({super.key});
  @override
  ConsumerState<NotificationPermissionRow> createState() =>
      _NotificationPermissionRowState();
}

class _NotificationPermissionRowState
    extends ConsumerState<NotificationPermissionRow> {
  bool? _allowed;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final state = await ref
          .read(boxControllerProvider)
          .notificationPermissionState();
      if (!mounted) return;
      setState(
        () => _allowed = state['granted'] == true && state['enabled'] == true,
      );
    } catch (_) {
      if (mounted) setState(() => _allowed = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final allowed = _allowed;
    final subtitle = allowed == null
        ? context.tr('Unavailable')
        : allowed
        ? context.tr('Allowed')
        : context.tr('Blocked — turn on in system settings');
    return ListItem(
      leading: const GlyphIcon(AppGlyphs.status),
      title: Text(context.tr('Notification permission')),
      subtitle: Text(subtitle),
      trailing: IconButton(
        icon: const GlyphIcon(AppGlyphs.openExternal),
        tooltip: context.tr('Open system settings'),
        onPressed: () async {
          await ref.read(boxControllerProvider).openNotificationSettings();
          await _load();
        },
      ),
    );
  }
}

/// Bettbox's OEM keep-alive switch: repost the service notification on a
/// HIGH-importance channel. Some vendor ROMs demote or kill foreground services
/// whose notification is minimal, so the high channel is the opt-in workaround —
/// turning it on is a deliberate choice, confirmed first, because a prominent
/// notification is the point (and the cost).
class NotificationHighPrioritySetting extends ConsumerWidget {
  const NotificationHighPrioritySetting({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final box = ref.read(boxControllerProvider);
    final enabled = ref.watch(
      settingsProvider.select((s) => s['notificationHighPriority'] == true),
    );
    return ListItem.toggle(
      title: Text(context.tr('High-priority notification')),
      subtitle: Text(
        context.tr(
          'Post the service notification at high importance; some vendor ROMs keep the service alive better',
        ),
      ),
      value: enabled,
      onChanged: (value) async {
        // Turning it on is a deliberate choice: the setting trades a quiet
        // notification for prominence, so confirm before the write.
        if (value) {
          final ok = await confirm(
            context,
            'Enable high-priority notification?',
            message: 'High-importance notifications stay prominent. Keep this off when the service already runs fine.',
            action: 'Enable',
          );
          if (!ok) return;
        }
        await box.setSetting('notificationHighPriority', value, restart: false);
      },
    );
  }
}

/// The service notification's buttons. The host keeps a fixed order (stop, previous, next,
/// switch, reset) and shows the first three enabled ones, so the picker is a checkbox list
/// and whatever it saves is re-ordered and truncated by `ServiceNotification` itself.
///
/// An empty selection is valid and means "no buttons"; a missing key (older host) renders as
/// the built-in default set.
class NotificationActionsSetting extends ConsumerWidget {
  const NotificationActionsSetting({super.key});

  /// The host's button ids in its `ACTION_ORDER`, with the label the dialog shows.
  static const actions = <(String, String)>[
    ('stop', 'Stop'),
    ('previous', 'Previous'),
    ('next', 'Next'),
    ('switch', 'Switch…'),
    ('reset', 'Reset connections'),
  ];

  static const defaults = <String>['stop', 'next', 'switch'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The box is only used inside the tap callback; `read` is enough there, and
    // watching the whole state bridge rebuilt this row on unrelated changes.
    final box = ref.read(boxControllerProvider);
    final raw = ref.watch(
      settingsProvider.select((s) => s['notificationActions']),
    );
    final selected = raw is List ? raw.whereType<String>().toList() : defaults;
    return ListItem(
      title: Text(context.tr('Notification buttons')),
      subtitle: Text(
        _summary(context, selected),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () async {
        final saved = await showAppDialog<List<String>>(
          context,
          child: _NotificationActionsEditor(initial: selected),
        );
        if (saved != null) {
          await box.setSetting('notificationActions', saved, restart: false);
        }
      },
    );
  }

  String _summary(BuildContext context, List<String> selected) {
    if (selected.isEmpty) return context.tr('None');
    final names = selected.map((id) => _label(context, id));
    return names.join(', ');
  }

  String _label(BuildContext context, String id) => context.tr(
    actions.firstWhere((action) => action.$1 == id, orElse: () => (id, id)).$2,
  );
}

class _NotificationActionsEditor extends StatefulWidget {
  const _NotificationActionsEditor({required this.initial});

  final List<String> initial;

  @override
  State<_NotificationActionsEditor> createState() =>
      _NotificationActionsEditorState();
}

class _NotificationActionsEditorState
    extends State<_NotificationActionsEditor> {
  late final Set<String> _selected = {...widget.initial};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: context.tr('Notification buttons'),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      TextButton(
        // Keep the host's order, not the dialog's: the save is what the service reads.
        onPressed: () => Navigator.pop(
          context,
          NotificationActionsSetting.actions
              .map((a) => a.$1)
              .where(_selected.contains)
              .toList(),
        ),
        child: Text(context.tr('Save')),
      ),
    ],
    // Prism's own checkbox row, consistent with the app's ListItem primitives.
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            context.tr(
              'The first three of the enabled ones show, in a fixed order',
            ),
            style: AppTextStyle.caption1.of(context),
          ),
        ),
        for (final (id, label) in NotificationActionsSetting.actions)
          ListItem.checkbox(
            value: _selected.contains(id),
            title: Text(context.tr(label)),
            onChanged: (value) => setState(() {
              if (value == true) {
                _selected.add(id);
              } else {
                _selected.remove(id);
              }
            }),
          ),
      ],
    ),
  );
}
