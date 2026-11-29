import '../components/code_editor.dart';
import '../widgets.dart';

/// The JSON editor state the node and the configuration pages share: the code field with
/// its undo stack, the stored document the edit is measured against ([original]), and the
/// write [revision] the host handed back so stale writes can be refused. [error] is the
/// last save/check failure the page renders above the editor.
///
/// [adopt] re-baselines on a fresh load; [markSaved] re-baselines once content came back
/// persisted (the host's canonical bytes may differ from what was sent). Both keep
/// [dirty] honest without each page re-declaring the bookkeeping.
class JsonEditorSession {
  final JsonCodeController text = JsonCodeController();
  final UndoHistoryController undo = UndoHistoryController();

  /// The content the stored document last had; null until the first load lands.
  String? original, revision, error;

  bool get dirty => original != null && text.text != original;

  void adopt(String content, {String? revision}) {
    text.text = content;
    original = content;
    if (revision != null) this.revision = revision;
  }

  void markSaved(String content, {String? revision}) {
    text.text = content;
    original = content;
    if (revision != null) this.revision = revision;
  }

  void dispose() {
    text.dispose();
    undo.dispose();
  }
}
