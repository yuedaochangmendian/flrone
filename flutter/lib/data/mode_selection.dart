// The outbound mode's own memory of the choice made under it.
//
// rule / global / direct route differently, so the configuration and node a user
// picks for one are rarely the ones they want in another. Switching back used to
// keep whatever the last mode left selected. This remembers the settled choice
// per mode and restores it on the way back.
//
// It is a *memory*, not a second selection authority: `profile_selection.json`
// stays the single document Go builds from (ADR 0008 S4). The remembered ids are
// only ever replayed through the ordinary selection path, which resolves them
// against the profiles document and writes that authority again. The value lives
// in the Dart-owned `preferences` document beside the other shell state, so no
// Kotlin or Go reader gains a field.

/// The preference key holding `{mode: {groupId, memberId}}`.
const String modeSelectionPreferenceKey = 'modeSelections';

/// The preference key holding `{nodeId: mode}`: the outbound mode a node was
/// last used with. Selecting that node again returns to that mode.
const String nodeModePreferenceKey = 'nodeModes';

/// Reads the stored per-node modes. A node id or mode that is not a usable
/// value is dropped, so a half-written entry can never drive a switch.
Map<int, String> decodeNodeModes(Object? raw) {
  final remembered = <int, String>{};
  if (raw is! Map) return remembered;
  raw.forEach((node, mode) {
    final id = node is num
        ? node.toInt()
        : int.tryParse(node is String ? node : '');
    if (id == null || id <= 0 || mode is! String || mode.isEmpty) return;
    remembered[id] = mode.toLowerCase();
  });
  return remembered;
}

/// The wire shape of [remembered]; an empty memory removes the preference.
Object? encodeNodeModes(Map<int, String> remembered) {
  if (remembered.isEmpty) return null;
  return <String, dynamic>{
    for (final entry in remembered.entries) '${entry.key}': entry.value,
  };
}

/// One mode's remembered choice: the configuration (group) and the node inside it.
typedef ModeSelection = ({int groupId, int memberId});

/// Reads the stored memory. Absent, malformed or partially written entries are
/// dropped rather than trusted: a half-remembered id must never select a row.
Map<String, ModeSelection> decodeModeSelections(Object? raw) {
  final remembered = <String, ModeSelection>{};
  if (raw is! Map) return remembered;
  raw.forEach((mode, value) {
    if (mode is! String || mode.isEmpty || value is! Map) return;
    final groupId = (value['groupId'] as num?)?.toInt() ?? 0;
    final memberId = (value['memberId'] as num?)?.toInt() ?? 0;
    if (groupId <= 0 || memberId <= 0) return;
    remembered[mode] = (groupId: groupId, memberId: memberId);
  });
  return remembered;
}

/// The wire shape of [remembered]; an empty memory removes the preference.
Object? encodeModeSelections(Map<String, ModeSelection> remembered) {
  if (remembered.isEmpty) return null;
  return <String, dynamic>{
    for (final entry in remembered.entries)
      entry.key: <String, dynamic>{
        'groupId': entry.value.groupId,
        'memberId': entry.value.memberId,
      },
  };
}

/// Whether the mode's remembered node is still this mode's choice. A node the
/// user has since used under another mode has moved on; restoring it would undo
/// that later choice, so the mode memory stands aside and the node record decides.
bool modeNodeStillHeld(
  ModeSelection saved,
  String mode,
  Map<int, String> nodeModes,
) {
  final moved = nodeModes[saved.memberId];
  return moved == null || moved == mode;
}

/// The nodes whose last use was under [mode], in record order. This is the
/// per-node memory's only job: when a mode has no usable memory of its own,
/// a switch back can still reselect a node that belongs to it.
List<int> nodesForMode(Map<int, String> nodeModes, String mode) => [
  for (final entry in nodeModes.entries)
    if (entry.value == mode) entry.key,
];

/// The choice to restore when [mode] becomes active, or null when this mode has
/// no memory yet or already holds it. Comparing both ids matters: the same node
/// under a different configuration is a different exit.
ModeSelection? modeSelectionToRestore(
  Map<String, ModeSelection> remembered,
  String mode, {
  required int currentGroupId,
  required int currentMemberId,
}) {
  final saved = remembered[mode];
  if (saved == null) return null;
  if (saved.groupId == currentGroupId && saved.memberId == currentMemberId) {
    return null;
  }
  return saved;
}
