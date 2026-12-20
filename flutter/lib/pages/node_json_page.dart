import 'dart:async';

import '../ui/json/engine/schema_completion.dart';
import '../ui/json/relaxations.dart';
import '../widgets.dart';
import '../components/code_editor.dart';
import '../components/form.dart';

import 'json_editor_session.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// The raw JSON editor of one node: the canonical sing-box document, checked against the schema
/// (the outbound root, or none at all for a shape the schema does not describe) with
/// Throne's relaxations, completed per caret context, formatted by the engine, saved through
/// the `nodeUpdate` platform duty — whose Go stored validator is the final gate.
class NodeJsonPage extends ConsumerStatefulWidget {
  const NodeJsonPage({super.key, required this.id});
  final int id;
  @override
  ConsumerState<NodeJsonPage> createState() => _NodeJsonPageState();
}

/// Whether a save refusal is the "a field this build does not model" kind the
/// explicit lossy retry can repair. Value problems ("multiplex is not an
/// object", "stored tls block is not an object") and an unknown *type* are not
/// offered: stripping cannot fix them, so the normal error stays.
bool isUnsupportedStoredRefusal(String message) {
  final text = message.toLowerCase();
  if (!text.contains('not ported')) return false;
  return text.contains('field') || text.contains('unsupported');
}

class _NodeJsonPageState extends ConsumerState<NodeJsonPage> {
  final _session = JsonEditorSession();
  final _name = TextEditingController();
  SchemaCompletion? _completion;
  String? _loadError;
  String _nameOriginal = '';
  bool _saving = false, _loading = true, _formatting = false;
  Timer? _validateDebounce;
  // The name is a first-class part of the edit: a name-only change is dirty
  // too (the save button, the leave guard and the title dot all read this),
  // instead of being silently dropped as before.
  bool get _dirty =>
      _session.dirty ||
      (_session.original != null && _name.text.trim() != _nameOriginal);

  @override
  void initState() {
    super.initState();
    _session.text.addListener(_changed);
    _name.addListener(_nameEdited);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  void _nameEdited() => setState(() {});

  @override
  void dispose() {
    _validateDebounce?.cancel();
    _session.text.removeListener(_changed);
    _name.removeListener(_nameEdited);
    _session.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load({bool confirmDiscard = false}) async {
    // _loading starts true and only the load itself clears it, so guarding on it here made the first
    // load return before doing anything and the editor stayed an empty sheet.
    if (_saving) return;
    if (confirmDiscard &&
        _dirty &&
        !await confirm(context, 'Discard changes?', action: 'Discard')) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _loadError = null;
      _loading = true;
    });
    try {
      final data = json(
        await ref.read(boxControllerProvider).nodeConfig(widget.id),
      );
      if (!mounted) return;
      _name.text = data['name']?.toString() ?? '';
      _nameOriginal = _name.text.trim();
      final content = data['json']?.toString() ?? '';
      final document = await SchemaStore.get();
      SchemaCompletion? completion;
      List<JsonIssue> issues = const [];
      if (document != null) {
        final type = _documentType(content);
        final relaxations = ConfigurationJsonTables.relaxations(type);
        final roots = ConfigurationJsonTables.schemaRoots(
          endpoint: data['endpoint'] == true,
        );
        final validator = SchemaStore.validator(document, roots);
        final parsed = JsonTree.parse(content);
        final root = parsed.root;
        if (root == null) {
          // Empty or non-JSON stored content: surface the parse error instead of
          // force-unwrapping a null root and reporting a generic load failure.
          issues = [
            JsonIssue(Severity.error, parsed.error, '', parsed.errorSpan),
          ];
        } else if (validator != null) {
          relaxations.applyTo(validator);
          issues = validator.validate(root);
        }
        completion = SchemaCompletion(
          document,
          roots,
          typeAliases: relaxations.typeAliases,
        );
      }
      if (!mounted) return;
      setState(() {
        _session.adopt(content);
        _session.text.issues = issues;
        _completion = completion;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loadError = BoxController.describe(error);
          _loading = false;
        });
      }
    }
  }

  /// The configuration's own type name, for the relaxation tables.
  String _documentType(String content) {
    final parsed = JsonTree.parse(content);
    final type = parsed.root?.member('type');
    return type?.string ?? '';
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _validateDebounce?.cancel();
    _validateDebounce = Timer(const Duration(milliseconds: 300), _validate);
  }

  /// The validator answers per keystroke batch; a document that does not parse shows the parse error.
  void _validate() {
    if (!mounted) return;
    final documentSchema = _completion;
    final parsed = JsonTree.parse(_session.text.text);
    if (parsed.root == null) {
      setState(
        () => _session.text.issues = [
          JsonIssue(Severity.error, parsed.error, '', parsed.errorSpan),
        ],
      );
      return;
    }
    if (documentSchema == null) {
      setState(() => _session.text.issues = const []);
      return;
    }
    final validator = SchemaStore.validator(
      documentSchema.doc,
      documentSchema.roots,
    );
    if (validator == null) {
      setState(() => _session.text.issues = const []);
      return;
    }
    final type = _documentType(_session.text.text);
    ConfigurationJsonTables.relaxations(type).applyTo(validator);
    setState(() => _session.text.issues = validator.validate(parsed.root!));
  }

  Future<void> _format() async {
    if (_formatting) return;
    setState(() => _formatting = true);
    final formatted = formatJson(_session.text.text);
    if (!mounted) return;
    setState(() {
      _formatting = false;
      if (formatted != null) _session.text.text = formatted;
    });
    if (formatted == null) {
      showAppBanner(context, context.tr('Not valid JSON'));
    }
  }

  Future<void> _save({bool stripUnsupported = false}) async {
    if (_saving || _loading) return;
    // A blank document is the rename-only path in the host; treating it as a
    // content save would report "Done" while the stored node is unchanged.
    if (_session.text.text.trim().isEmpty) {
      showAppBanner(context, context.tr('Not valid JSON'));
      return;
    }
    final box = ref.read(boxControllerProvider);
    setState(() => _saving = true);
    try {
      await box.nodeUpdate(
        widget.id,
        _name.text.trim(),
        _session.text.text,
        stripUnsupported: stripUnsupported,
      );
      if (!mounted) return;
      // The host stores the canonical document; show those bytes so the page
      // does not keep claiming a dirty/old form after a successful save.
      final saved = json(await box.nodeConfig(widget.id));
      if (!mounted) return;
      setState(() {
        _session.markSaved(saved['json'] as String? ?? _session.text.text);
        _nameOriginal = _name.text.trim();
        _saving = false;
        _session.error = null;
      });
      showAppBanner(context, context.tr('Done'));
    } catch (error) {
      if (!mounted) return;
      final message = BoxController.describe(error);
      // The stored row carries a field this build does not model. The default
      // save is strict; offer the explicit lossy retry instead of forcing the
      // user to delete and recreate the node. A refusal the strip cannot fix
      // (a bad value, an unknown type) keeps the plain error.
      if (!stripUnsupported && isUnsupportedStoredRefusal(message)) {
        setState(() => _saving = false);
        final confirmed = await confirm(
          context,
          'Remove unsupported fields and save?',
          action: 'Remove and save',
        );
        if (!mounted) return;
        if (confirmed) {
          await _save(stripUnsupported: true);
          return;
        }
        setState(() => _session.error = message);
        return;
      }
      setState(() {
        _saving = false;
        _session.error = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      title: _name.text.isEmpty
          ? context.tr('Edit')
          : _name.text.toString() + (_dirty ? ' •' : ''),
      isLoading: _loading,
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: _saving || _loading || !_dirty ? null : _save,
      ),
      iconActions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Reload'),
          onPressed: _saving || _loading
              ? null
              : () => _load(confirmDiscard: true),
        ),
        IconButtonData(
          glyph: AppGlyphs.code,
          tooltip: context.tr('Format'),
          onPressed: _saving || _loading ? null : _format,
        ),
      ],
      body: _loading
          ? const SizedBox.shrink()
          : _loadError != null
          ? ErrorState(_loadError!, retry: _load)
          : BoxEditGuard(
              dirty: _dirty,
              busy: _saving,
              child: AppBarClearance(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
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
                    Padding(
                      padding: context.listInsets.page(
                        top: infoSectionContentGap,
                      ),
                      child: FormRow(
                        title: context.tr('Name'),
                        trailing: FormRowTextField(controller: _name),
                      ),
                    ),
                    JsonIssuesStrip(
                      issues: _session.text.issues,
                      text: _session.text.text,
                      controller: _session.text,
                    ),
                    Expanded(
                      child: CodeEditor(
                        controller: _session.text,
                        undoController: _session.undo,
                        completion: _completion,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
