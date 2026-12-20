import 'package:flrone/box.dart';
import 'package:flrone/l10n.dart';
import 'package:flrone/ui/ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../box_scaffold.dart';
import '../providers/box_providers.dart';

// Settings controls shared by every settings page. Each writes through
// `settings.set` with the Throne key name, so nothing here introduces a second
// storage or a second restart story.

Widget _enabledSetting(bool enabled, Widget child) =>
    enabled ? child : Opacity(opacity: .38, child: IgnorePointer(child: child));

/// A row that edits one text in Prism's floating dialog, the stored value kept
/// readable on the row.
///
/// Prism's `ListItem.input` shows the title alone and keeps the value for its
/// dialog. The forms here read "title … value" the way their picker rows do,
/// so the value goes back in as the row's trailing text, in the style a
/// picker's value takes; an empty value leaves the slot to [trailing].
class InputListItem extends StatelessWidget {
  const InputListItem({
    super.key,
    required this.title,
    required this.dialogTitle,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.trailing,
    this.suffixText,
    this.hintText,
    this.validator,
    this.maxLength,
    this.keyboardType,
    this.resetValue,
  });

  final Widget title;
  final Widget? subtitle, leading, trailing;
  final String dialogTitle, value;
  final String? suffixText, hintText, resetValue;
  final ValueChanged<String?> onChanged;
  final FormFieldValidator<String>? validator;
  final int? maxLength;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) => ListItem.input(
    title: title,
    subtitle: subtitle,
    leading: leading,
    trailing: value.isEmpty
        ? trailing
        : Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.listValueStyle,
          ),
    dialogTitle: dialogTitle,
    value: value,
    suffixText: suffixText,
    hintText: hintText,
    onChanged: onChanged,
    validator: validator,
    maxLength: maxLength,
    keyboardType: keyboardType,
    resetValue: resetValue,
  );
}

/// Throne settings that the B-box UI never had.
///
/// They use the same primitives as every other sheet here ([ListItem.toggle],
/// [ListItem.input], [ListItem.options]) and write through `settings.set` with the Throne key name,
/// so nothing here introduces a second storage or a second restart story.
class SettingToggle extends ConsumerWidget {
  const SettingToggle(
    this.title,
    this.setting, {
    super.key,
    this.restart = true,
    this.autoRestart = false,
    this.enabled = true,
  });
  final String title, setting;
  final bool restart, autoRestart, enabled;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only this row's own value: watching the whole map rebuilt every control on the page
    // whenever any unrelated setting changed.
    final enabledValue = ref.watch(settingsProvider.select((s) => s[setting]));
    final serviceSettingsChanging = ref.watch(serviceSettingsChangingProvider);
    final transitioning = ref.watch(transitioningProvider);
    final remote = ref.watch(remoteProvider);
    final box = ref.read(boxControllerProvider);
    return _enabledSetting(
      enabled,
      ListItem.toggle(
        title: Text(context.tr(title)),
        value: enabledValue == true,
        onChanged:
            !enabled ||
                serviceSettingsChanging ||
                autoRestart && transitioning && !remote
            ? null
            : (value) => box.setSetting(
                setting,
                value,
                restart: restart,
                autoRestart: autoRestart,
              ),
      ),
    );
  }
}

class SettingNumber extends ConsumerWidget {
  const SettingNumber(
    this.title,
    this.setting, {
    super.key,
    this.min,
    this.max,
    this.unit,
    this.autoRestart = false,
    this.enabled = true,
  });
  final String title, setting;
  final int? min, max;
  final String? unit;
  final bool autoRestart, enabled;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = (ref.watch(settingsProvider.select((s) => s[setting])) ?? 0)
        .toString();
    final box = ref.read(boxControllerProvider);
    return _enabledSetting(
      enabled,
      InputListItem(
        title: Text(context.tr(title)),
        dialogTitle: context.tr(title),
        value: value,
        suffixText: unit,
        keyboardType: TextInputType.number,
        validator: (number) {
          final parsed = int.tryParse(number ?? '');
          if (parsed == null) return context.tr('Invalid number');
          // Say the real bound: the old '$min–$max' read "0–null" for every
          // min-only field (most of them).
          if (min != null && parsed < min!) {
            final message = max == null
                ? context.tr('Must be at least {min}')
                : context.tr('Must be between {min} and {max}');
            return message
                .replaceAll('{min}', '$min')
                .replaceAll('{max}', '$max');
          }
          if (max != null && parsed > max!) {
            final message = min == null
                ? context.tr('Must be at most {max}')
                : context.tr('Must be between {min} and {max}');
            return message
                .replaceAll('{min}', '$min')
                .replaceAll('{max}', '$max');
          }
          return null;
        },
        onChanged: (changed) {
          if (enabled && changed != null) {
            box.setSetting(
              setting,
              int.parse(changed),
              autoRestart: autoRestart,
            );
          }
        },
      ),
    );
  }
}

class SettingText extends ConsumerWidget {
  const SettingText(
    this.title,
    this.setting, {
    super.key,
    this.hint,
    this.restart = true,
    this.enabled = true,
  });
  final String title, setting;
  final String? hint;

  /// False when the host applies the value on its own next read (a notification text,
  /// say) and no restart badge should appear for a running service.
  final bool restart, enabled;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = (ref.watch(settingsProvider.select((s) => s[setting])) ?? '')
        .toString();
    final box = ref.read(boxControllerProvider);
    // The row carries the stored value; the hint (an example, an "empty means…") is the dialog's
    // placeholder, and only stands in on the row while nothing is configured yet.
    return _enabledSetting(
      enabled,
      InputListItem(
        title: Text(context.tr(title)),
        subtitle: value.isEmpty && hint != null
            ? Text(context.tr(hint!))
            : null,
        dialogTitle: context.tr(title),
        value: value,
        hintText: hint == null ? null : context.tr(hint!),
        onChanged: (changed) {
          if (enabled && changed != null) {
            box.setSetting(setting, changed, restart: restart);
          }
        },
      ),
    );
  }
}

/// A setting Throne stores as one raw text: the custom inbound and the DNS object are JSON
/// documents, edited here as the text they are until the schema-aware editor takes over.
///
/// Unlike [SettingLines] this writes the string back unchanged — no line splitting, no trimming —
/// because the value is a document, not a list.
class SettingJson extends ConsumerWidget {
  const SettingJson(
    this.title,
    this.setting, {
    super.key,
    this.hint,
    this.autoRestart = false,
  });
  final String title, setting;
  final String? hint;
  final bool autoRestart;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = (ref.watch(settingsProvider.select((s) => s[setting])) ?? '')
        .toString();
    final box = ref.read(boxControllerProvider);
    return ListItem(
      title: Text(context.tr(title)),
      subtitle: Text(
        value.isEmpty ? context.tr(hint ?? 'Empty') : value,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () async {
        final saved = await showAppDialog<String>(
          context,
          child: _JsonEditor(
            title: context.tr(title),
            initial: value,
            hint: hint,
          ),
        );
        if (saved != null && context.mounted) {
          box.setSetting(setting, saved, autoRestart: autoRestart);
        }
      },
    );
  }
}

class _JsonEditor extends StatefulWidget {
  const _JsonEditor({required this.title, required this.initial, this.hint});
  final String title, initial;
  final String? hint;
  @override
  State<_JsonEditor> createState() => _JsonEditorState();
}

class _JsonEditorState extends State<_JsonEditor> {
  late final _controller = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    hasFields: true,
    title: widget.title,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.hint != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              context.tr(widget.hint!),
              style: AppTextStyle.caption1.of(context),
            ),
          ),
        TextField(
          controller: _controller,
          minLines: 6,
          maxLines: 16,
          autocorrect: false,
          keyboardType: TextInputType.multiline,
          style: const TextStyle(fontFamily: 'JetBrainsMono'),
          decoration: const InputDecoration(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: Text(context.tr('Save')),
      ),
    ],
  );
}

/// A DNS server row whose dialog offers the presets and the servers typed before, as the native
/// editable combo box does (DnsServerSuggestions over DnsServerHistory::Fill). A picked server
/// saves and joins the history; the field itself takes anything.
class SettingDnsServer extends ConsumerWidget {
  const SettingDnsServer(
    this.title,
    this.setting, {
    super.key,
    this.hint,
    required this.kind,
  });
  final String title, setting, kind;
  final String? hint;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = (ref.watch(settingsProvider.select((s) => s[setting])) ?? '')
        .toString();
    final box = ref.read(boxControllerProvider);
    return ListItem(
      title: Text(context.tr(title)),
      subtitle: hint == null || value.isNotEmpty
          ? null
          : Text(context.tr(hint!)),
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 180),
        child: Text(
          value,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.end,
        ),
      ),
      onTap: () async {
        // A missing suggestion list (the API is off) only leaves the field freehand.
        var suggestions = const <String>[];
        try {
          final wire = json(await box.dnsSuggestions());
          suggestions = (wire[kind] as List? ?? const [])
              .whereType<String>()
              .toList();
        } catch (_) {}
        if (!context.mounted) return;
        final picked = await showAppDialog<String>(
          context,
          child: _DnsServerDialog(
            title: context.tr(title),
            initial: value,
            suggestions: suggestions,
          ),
        );
        if (picked != null && context.mounted) box.setSetting(setting, picked);
      },
    );
  }
}

class _DnsServerDialog extends StatefulWidget {
  const _DnsServerDialog({
    required this.title,
    required this.initial,
    required this.suggestions,
  });
  final String title, initial;
  final List<String> suggestions;
  @override
  State<_DnsServerDialog> createState() => _DnsServerDialogState();
}

class _DnsServerDialogState extends State<_DnsServerDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    hasFields: true,
    title: widget.title,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _controller,
          autocorrect: false,
          keyboardType: TextInputType.text,
          decoration: const InputDecoration(),
        ),
        if (widget.suggestions.isNotEmpty)
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final server in widget.suggestions)
                  ListItem(
                    title: Text(
                      server,
                      style: AppTextStyle.footnote.of(context),
                    ),
                    onTap: () => Navigator.pop(context, server),
                  ),
              ],
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: Text(context.tr('Save')),
      ),
    ],
  );
}

/// A setting chosen from a fixed, non-empty list of [options].
class SettingChoice<T> extends ConsumerWidget {
  const SettingChoice(
    this.title,
    this.setting, {
    super.key,
    required this.options,
    required this.text,
    this.autoRestart = false,
    this.enabled = true,
  }) : assert(options.length > 0, 'SettingChoice needs at least one option');
  final String title, setting;
  final List<T> options;
  final String Function(T value) text;
  final bool autoRestart, enabled;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stored = ref.watch(settingsProvider.select((s) => s[setting]));
    final box = ref.read(boxControllerProvider);
    // A stored value of the row's type is rendered verbatim even when it is not
    // in `options`; only a value of another type (a renamed or migrated setting)
    // has to fall back, because the typed options row can only render a T.
    final selected = stored is T ? stored : options.first;
    return _enabledSetting(
      enabled,
      ListItem<T>.options(
        title: Text(context.tr(title)),
        options: options,
        textBuilder: (value) => context.tr(text(value)),
        value: selected,
        onChanged: (changed) {
          if (enabled) {
            box.setSetting(setting, changed, autoRestart: autoRestart);
          }
        },
      ),
    );
  }
}

/// A setting Throne stores as a list of lines — private ranges, hosts rows, WARP addresses.
///
/// The sheet shows the list inline; editing opens a dialog over it, matching how the other
/// primitives edit a single value rather than pushing a page.
class SettingLines extends ConsumerWidget {
  const SettingLines(
    this.title,
    this.setting, {
    super.key,
    this.hint,
    this.autoRestart = false,
  });
  final String title, setting;
  final String? hint;
  final bool autoRestart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Hosts have kept this setting as a newline string at times, so both shapes are accepted here.
    final raw = ref.watch(settingsProvider.select((s) => s[setting]));
    final lines = raw is List
        ? raw.whereType<String>().toList()
        : raw is String
        ? raw
              .split('\n')
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .toList()
        : const <String>[];
    return ListItem(
      title: Text(context.tr(title)),
      subtitle: lines.isEmpty
          ? Text(context.tr('Built-in defaults'))
          : Text(
              lines.join(', '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      onTap: () => _edit(context, ref.read(boxControllerProvider), lines),
    );
  }

  Future<void> _edit(
    BuildContext context,
    BoxController box,
    List<String> lines,
  ) async {
    final saved = await showAppDialog<String>(
      context,
      child: _LinesEditor(
        title: context.tr(title),
        hint: hint == null ? null : context.tr(hint!),
        initial: lines.join('\n'),
      ),
    );
    if (saved != null) {
      final value = saved
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      box.setSetting(setting, value, autoRestart: autoRestart);
    }
  }
}

/// The editor body owns its controller so the dialog's closing animation can still
/// touch the [TextField] after the pop future completes.
class _LinesEditor extends StatefulWidget {
  const _LinesEditor({required this.title, required this.initial, this.hint});
  final String title;
  final String initial;
  final String? hint;
  @override
  State<_LinesEditor> createState() => _LinesEditorState();
}

class _LinesEditorState extends State<_LinesEditor> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    hasFields: true,
    title: widget.title,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.hint != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(widget.hint!, style: AppTextStyle.caption1.of(context)),
          ),
        TextField(
          controller: _controller,
          minLines: 3,
          maxLines: 10,
          autocorrect: false,
          keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: Text(context.tr('Save')),
      ),
    ],
  );
}

/// The page action that returns the listed settings to their Throne defaults: the rows are dropped
/// so every read falls back to the default the schema carries. Each settings page lists its own keys.
IconButtonData restoreDefaultsAction(BuildContext context, List<String> keys) =>
    IconButtonData(
      glyph: AppGlyphs.reset,
      tooltip: context.tr('Restore defaults'),
      onPressed: () async {
        final box = context.box;
        final ok = await confirm(
          context,
          'Restore defaults?',
          action: 'Restore',
          message: context.tr(
            'Every setting on this page returns to its Throne default.',
          ),
        );
        if (ok) await box.resetSettings(keys);
      },
    );
