import '../widgets.dart';
import '../components/code_editor.dart';
import '../components/config_restart_notice.dart';
import '../data/config_apply.dart';
import '../ui/json/engine/json_tree.dart';
import '../ui/json/engine/schema_validator.dart';
import 'json_editor_session.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

class ConfigurationEditor extends ConsumerStatefulWidget {
  const ConfigurationEditor({super.key, required this.profile});
  final Json profile;
  @override
  ConsumerState<ConfigurationEditor> createState() =>
      _ConfigurationEditorState();
}

class _ConfigurationEditorState extends ConsumerState<ConfigurationEditor> {
  final _session = JsonEditorSession();
  final _find = TextEditingController();
  bool _saving = false, _checking = false, _loading = false, _search = false;

  @override
  void initState() {
    super.initState();
    _session.text.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  void _changed() {
    if (!mounted) return;
    // The manifest is not a sing-box document: the only annotations are the parser's own.
    final parsed = JsonTree.parse(_session.text.text);
    _session.text.issues = parsed.ok
        ? const []
        : [JsonIssue(Severity.error, parsed.error, '', parsed.errorSpan)];
    setState(() {});
  }

  @override
  void dispose() {
    _session.dispose();
    _find.dispose();
    super.dispose();
  }

  Future<void> _load({bool confirmDiscard = false}) async {
    if (_saving || _checking || _loading) return;
    if (confirmDiscard &&
        _session.dirty &&
        !await confirm(context, 'Discard changes?', action: 'Discard')) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _session.error = null;
      _loading = true;
    });
    try {
      final data = json(
        await ref
            .read(boxControllerProvider)
            .configurationConfig(widget.profile['id']),
      );
      final content = data['content'] as String;
      if (!mounted) return;
      setState(
        () => _session.adopt(content, revision: data['revision'] as String),
      );
    } catch (error) {
      if (mounted) {
        setState(() => _session.error = BoxController.describe(error));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (_saving || _checking || _loading || _session.revision == null) return;
    final box = ref.read(boxControllerProvider);
    setState(() {
      _saving = true;
      _session.error = null;
    });
    try {
      final saved = json(
        await box.configurationWrite(
          widget.profile['id'],
          _session.text.text,
          _session.revision,
        ),
      );
      if (mounted) {
        setState(() {
          _session.markSaved(
            _session.text.text,
            revision: saved['revision'] as String,
          );
        });
        showAppBanner(context, context.tr('Done'));
        // The core does not reload a saved document: tell the user the running
        // process still uses the old one until it is restarted.
        if (configChangeNeedsRestart(ref.read(boxControllerProvider).running)) {
          showAppBanner(
            context,
            context.tr('Restart the service to apply configuration changes'),
          );
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _session.error = BoxController.describe(error));
      }
    }
    if (mounted) setState(() => _saving = false);
  }

  /// The template seeds an empty document only. A populated one keeps its
  /// content: the button is disabled then (see the toolbar), so this guard is
  /// the last line, not a silent no-op the user can hit.
  bool get _templateApplies {
    final text = _session.text.text.trim();
    return text.isEmpty || text == '{}';
  }

  void _applyTemplate() {
    if (!_templateApplies) return;
    _session.text.text = '''
{
  "name": "",
  "url": "",
  "nodes": []
}''';
  }

  Future<void> _check({bool format = false}) async {
    if (_checking || _saving || _loading) return;
    final box = ref.read(boxControllerProvider);
    setState(() {
      _checking = true;
      _session.error = null;
    });
    try {
      if (format) {
        // The engine pretty-prints locally; the whitelist check still needs the bridge.
        final formatted = formatJson(_session.text.text);
        if (!mounted) return;
        if (formatted == null) {
          setState(() => _session.error = context.tr('Not valid JSON'));
          return;
        }
        _session.text.text = formatted;
        showAppBanner(context, context.tr('Done'));
      } else {
        // A successful check answers nothing: the bridge reports every refusal
        // as an error, so completing the call is the verdict. The old null
        // check made the success banner unreachable.
        await box.configCheck(_session.text.text);
        if (!mounted) return;
        showAppBanner(context, context.tr('Configuration is valid'));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _session.error = BoxController.describe(error));
      }
    }
    // finally, not the tail: the early `return` on invalid JSON used to skip
    // the reset and leave every button disabled and the editor read-only.
    finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _nextMatch() {
    final query = _find.text;
    if (query.isEmpty) return;
    var start = _session.text.selection.isValid
        ? _session.text.selection.end
        : 0;
    var index = _session.text.text.indexOf(query, start);
    if (index < 0) index = _session.text.text.indexOf(query);
    if (index < 0) return;
    _session.text.selection = TextSelection(
      baseOffset: index,
      extentOffset: index + query.length,
    );
  }

  @override
  Widget build(BuildContext context) => BoxEditGuard(
    dirty: _session.dirty,
    busy: _saving || _checking || _loading,
    child: Scaffold(
      title: widget.profile['name'].toString() + (_session.dirty ? ' •' : ''),
      isLoading:
          _saving ||
          _checking ||
          _loading ||
          (_session.original == null && _session.error == null),
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: _saving || _checking || _loading || _session.original == null
            ? null
            : _save,
      ),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Reload'),
          onPressed: _saving || _checking || _loading
              ? null
              : () => _load(confirmDiscard: true),
        ),
        IconButtonData(
          glyph: AppGlyphs.add,
          tooltip: context.tr('Template'),
          // The template seeds an empty document; on a populated one it would
          // be a silent no-op, so the control is disabled instead.
          onPressed: _saving || _checking || _loading || !_templateApplies
              ? null
              : _applyTemplate,
        ),
        IconButtonData(
          glyph: AppGlyphs.code,
          tooltip: context.tr('Format'),
          onPressed:
              _saving || _checking || _loading || _session.original == null
              ? null
              : () => _check(format: true),
        ),
        IconButtonData(
          glyph: AppGlyphs.verified,
          tooltip: context.tr('Validate'),
          onPressed:
              _saving || _checking || _loading || _session.original == null
              ? null
              : _check,
        ),
        IconButtonData(
          glyph: AppGlyphs.search,
          tooltip: context.tr('Search'),
          onPressed: () => setState(() => _search = !_search),
        ),
        IconButtonData(
          glyph: AppGlyphs.undo,
          tooltip: context.tr('Undo'),
          onPressed: _saving || _checking || _loading
              ? null
              : _session.undo.undo,
        ),
        IconButtonData(
          glyph: AppGlyphs.redo,
          tooltip: context.tr('Redo'),
          onPressed: _saving || _checking || _loading
              ? null
              : _session.undo.redo,
        ),
      ],
      body: AppBarClearance(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.paddingOf(context).bottom,
          ),
          child: Column(
            children: [
              const ConfigRestartNotice(),
              if (_search)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    controller: _find,
                    autofocus: true,
                    onSubmitted: (_) => _nextMatch(),
                    decoration: InputDecoration(
                      hintText: context.tr('Search'),
                      suffixIcon: IconButton(
                        // Icon-only: the tooltip is the button's only name.
                        tooltip: context.tr('Next match'),
                        icon: const GlyphIcon(AppGlyphs.arrowDown),
                        onPressed: _nextMatch,
                      ),
                    ),
                  ),
                ),
              if (_session.error != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  color: context.colorScheme.errorContainer,
                  child: SelectableText(
                    _session.error!,
                    style: TextStyle(
                      color: context.colorScheme.onErrorContainer,
                    ),
                  ),
                ),
              if (widget.profile['remote'] == true)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    context.tr(
                      'Configuration changes will replace the remote content until its next update.',
                    ),
                    style: context.listCaptionStyle,
                  ),
                ),
              Expanded(
                child: _session.original == null
                    ? _session.error == null
                          ? const SizedBox.shrink()
                          : ErrorState(_session.error!, retry: _load)
                    : Column(
                        children: [
                          JsonIssuesStrip(
                            issues: _session.text.issues,
                            text: _session.text.text,
                            controller: _session.text,
                          ),
                          Expanded(
                            child: CodeEditor(
                              controller: _session.text,
                              undoController: _session.undo,
                              readOnly: _saving || _checking || _loading,
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
