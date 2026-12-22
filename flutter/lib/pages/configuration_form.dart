import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import '../components/form.dart';
import 'configuration_editor.dart';

Future<Json> decodeImport(BoxController box, String text) async {
  // The host runs Throne's own importer: share links, base64 subscriptions and JSON/YAML documents
  // all come back as the same editor draft, and invalid text reports the importer's own reason.
  return json(await box.configurationDecodeIntent(text.trim()));
}

class ConfigurationForm extends ConsumerStatefulWidget {
  const ConfigurationForm({
    super.key,
    required this.initial,
    this.onNodeImported,
  });
  final Json initial;

  /// A single node was imported into the node container. The screen hosting this
  /// form switches to its node page: the container is hidden from the profile
  /// grid, so without the switch the just-imported node would land nowhere the
  /// user can see.
  final VoidCallback? onNodeImported;

  /// Raised when a single node was imported by a form that has no
  /// [onNodeImported] callback to call — a platform import intent (a share
  /// link, a file the system handed the app) opens this form from outside the
  /// configurations screen, which owns the page switch. The node is in the
  /// hidden container, so the import only ends somewhere visible if that screen
  /// switches to its node page.
  ///
  /// A notifier rather than a flag the screen reads on its next build: the
  /// import does not rebuild the screen (it is a host write, and the catalog
  /// refresh that follows is debounced), so a build-time flag could sit
  /// unread. The screen listens and switches; the value stays raised so a
  /// screen that was not mounted yet still sees it on its first build.
  static final ValueNotifier<bool> pendingSingleNodeImport =
      ValueNotifier<bool>(false);

  @override
  ConsumerState<ConfigurationForm> createState() => _ConfigurationFormState();
}

class _ConfigurationFormState extends ConsumerState<ConfigurationForm> {
  late final _name = TextEditingController(
    text: widget.initial['name'] as String? ?? '',
  );
  late final _url = TextEditingController(
    text: widget.initial['url'] as String? ?? '',
  );
  late final _interval = TextEditingController(
    text: (widget.initial['interval'] ?? 1440).toString(),
  );
  late bool _remote = widget.initial['remote'] == true || _url.text.isNotEmpty;
  late bool _auto = widget.initial['autoUpdate'] != false;
  bool _saving = false, _attempted = false;
  // Anything the user touched: the sheet's dismiss guard asks before throwing
  // the edits away.
  bool _dirty = false;
  String? _errorMessage;

  ({String field, String message})? get _issue {
    // A subscription names itself (Profile-Title, then the URL host), so its
    // name is optional; a local profile is named by the user.
    if (!_remote && _name.text.trim().isEmpty) {
      return (
        field: 'name',
        message: '${context.tr('Name')}: ${context.tr('Required')}',
      );
    }
    if (!_remote) return null;
    final uri = Uri.tryParse(_url.text.trim());
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      return (field: 'url', message: context.tr('sing-box JSON URL'));
    }
    if (_auto && (int.tryParse(_interval.text) ?? 0) < 15) {
      return (field: 'interval', message: context.tr('At least 15 minutes'));
    }
    return null;
  }

  void _changed(String _) {
    _dirty = true;
    if (_attempted) {
      setState(() {
        _errorMessage = null;
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _interval.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final imported = (widget.initial['nodeCount'] as num?)?.toInt();
    if (_issue != null) {
      setState(() => _attempted = true);
      return;
    }
    final box = ref.read(boxControllerProvider);
    setState(() => _saving = true);
    try {
      final interval = int.tryParse(_interval.text);
      final previousInterval =
          (widget.initial['interval'] as num?)?.toInt() ?? 1440;
      await box.configurationSave({
        ...widget.initial,
        'name': _name.text.trim(),
        'url': _remote ? _url.text.trim() : '',
        'autoUpdate': _remote && _auto,
        'interval': interval != null && interval >= 15
            ? interval
            : previousInterval >= 15
            ? previousInterval
            : 1440,
      });
      // A single node goes into the hidden node container, not into the grid: the host that opened this
      // form switches to its node page so the import ends where the node is visible. Switch before the
      // pop: the callback belongs to the page under this sheet, and popping first can unmount it.
      if (imported == 1 && !_remote) {
        if (widget.onNodeImported != null) {
          widget.onNodeImported!.call();
        } else {
          // No host screen to tell (a platform import intent): raise the note
          // the configurations screen listens for.
          ConfigurationForm.pendingSingleNodeImport.value = true;
        }
      }
      if (!mounted) return;
      // Clear the guard before closing: BoxEditGuard.busy vetoes a pop while a
      // save is in flight, so popping first left the subscription sheet open.
      setState(() {
        _saving = false;
        _dirty = false;
      });
      await Future<void>.delayed(Duration.zero);
      if (mounted) context.safeNestedPop();
      return;
    } catch (error) {
      // A subscription is downloaded and validated before its row exists, so a failure comes back here with the
      // reason (an HTTP status, an empty body, a blocked web page) and leaves no group behind. Keep the sheet open
      // and show the reason on the form's error line, not only as a transient message.
      box.report(error);
      if (mounted) {
        setState(() => _errorMessage = BoxController.describe(error));
      }
    }
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final issue = _attempted ? _issue : null;
    final imported = (widget.initial['nodeCount'] as num?)?.toInt();
    return BoxEditGuard(
      dirty: _dirty && !_saving,
      busy: _saving,
      child: BoxPage(
        title: widget.initial['id'] == null ? 'Add profile' : 'Edit',
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: context.tr('Save'),
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
        error: _errorMessage ?? issue?.message,
        loading: _saving,
        absorbing: _saving,
        children: [
          generateSection(
            items: [
              FormRow(
                title: context.tr('Name'),
                invalid: issue?.field == 'name',
                trailing: FormRowTextField(
                  controller: _name,
                  hintText: context.tr(_remote ? 'Optional' : 'Required'),
                  textInputAction: TextInputAction.next,
                  onChanged: _changed,
                ),
              ),
              FormRow(
                title: context.tr('Remote'),
                onPressed: () => setState(() {
                  _remote = !_remote;
                  _dirty = true;
                }),
                trailing: Switch(
                  value: _remote,
                  onChanged: (value) => setState(() {
                    _remote = value;
                    _dirty = true;
                  }),
                ),
              ),
              if (_remote)
                FormRow(
                  title: context.tr('URL'),
                  invalid: issue?.field == 'url',
                  trailing: FormRowTextField(
                    controller: _url,
                    hintText: context.tr('Required'),
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.next,
                    autocorrect: false,
                    onChanged: _changed,
                  ),
                ),
            ],
            footer: _remote
                ? context.tr(
                    'This URL must serve a sing-box JSON configuration.',
                  )
                : imported == null
                ? null
                : imported == 1
                ? context.tr('One node will be imported into the node list.')
                : '$imported ${context.tr('nodes will be imported.')}',
          ),
          if (_remote)
            generateSection(
              items: [
                FormRow(
                  title: context.tr('Auto update'),
                  onPressed: () => setState(() {
                    _auto = !_auto;
                    _dirty = true;
                  }),
                  trailing: Switch(
                    value: _auto,
                    onChanged: (value) => setState(() {
                      _auto = value;
                      _dirty = true;
                    }),
                  ),
                ),
                if (_auto)
                  FormRow(
                    title: context.tr('Update interval'),
                    invalid: issue?.field == 'interval',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        Flexible(
                          child: FormRowTextField(
                            controller: _interval,
                            hintText: context.tr('Required'),
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.done,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                            ],
                            onChanged: _changed,
                          ),
                        ),
                        Text(
                          context.tr('minutes'),
                          style: AppTextStyle.subheadline.of(context),
                        ),
                      ],
                    ),
                  ),
              ],
              footer: _auto ? context.tr('At least 15 minutes') : null,
            ),
          if (widget.initial['id'] != null)
            generateSection(
              items: [
                ListItem.open(
                  title: Text(context.tr('Open configuration')),
                  leading: const GlyphIcon(AppGlyphs.code),
                  widget: ConfigurationEditor(profile: widget.initial),
                ),
                ListItem(
                  title: Text(context.tr('Last updated')),
                  subtitle: Text(
                    (widget.initial['updatedAt'] as num? ?? 0) <= 0
                        ? context.tr('Unknown')
                        : localDate(widget.initial['updatedAt']),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
