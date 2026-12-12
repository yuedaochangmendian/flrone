// The per-mode selection memory: the pure storage helpers behind modeSet.

import 'package:flrone/data/mode_selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a stored memory round-trips through the preference shape', () {
    const remembered = {
      'rule': (groupId: 7, memberId: 12),
      'global': (groupId: 9, memberId: 20),
    };
    final wire = encodeModeSelections(remembered);
    expect(wire, {
      'rule': {'groupId': 7, 'memberId': 12},
      'global': {'groupId': 9, 'memberId': 20},
    });
    expect(decodeModeSelections(wire), remembered);
    expect(encodeModeSelections(const {}), isNull);
  });

  test('a malformed or half-written entry is dropped, not trusted', () {
    expect(decodeModeSelections(null), isEmpty);
    expect(decodeModeSelections('rule'), isEmpty);
    expect(
      decodeModeSelections({
        'rule': {'groupId': 7, 'memberId': 12},
        'global': {'groupId': 0, 'memberId': 20},
        'direct': {'memberId': 30},
        'broken': 'nope',
        7: {'groupId': 1, 'memberId': 2},
      }),
      {'rule': (groupId: 7, memberId: 12)},
    );
  });

  test('a mode restores only when its memory differs from the live choice', () {
    const remembered = {
      'rule': (groupId: 7, memberId: 12),
      'global': (groupId: 9, memberId: 20),
    };
    expect(
      modeSelectionToRestore(
        remembered,
        'direct',
        currentGroupId: 9,
        currentMemberId: 20,
      ),
      isNull,
    );
    expect(
      modeSelectionToRestore(
        remembered,
        'rule',
        currentGroupId: 7,
        currentMemberId: 12,
      ),
      isNull,
      reason: 'already on the remembered node',
    );
    expect(
      modeSelectionToRestore(
        remembered,
        'global',
        currentGroupId: 9,
        currentMemberId: 20,
      ),
      isNull,
    );
    expect(
      modeSelectionToRestore(
        remembered,
        'rule',
        currentGroupId: 9,
        currentMemberId: 20,
      ),
      (groupId: 7, memberId: 12),
    );
    // The same node under another configuration is a different exit.
    expect(
      modeSelectionToRestore(
        remembered,
        'rule',
        currentGroupId: 9,
        currentMemberId: 12,
      ),
      (groupId: 7, memberId: 12),
    );
  });

  test('per-node modes round-trip and drop unusable entries', () {
    const remembered = {12: 'rule', 20: 'global'};
    final wire = encodeNodeModes(remembered);
    expect(wire, {'12': 'rule', '20': 'global'});
    expect(decodeNodeModes(wire), remembered);
    expect(encodeNodeModes(const {}), isNull);
    expect(decodeNodeModes(null), isEmpty);
    expect(
      decodeNodeModes({
        '12': 'Rule',
        '0': 'rule',
        '-3': 'rule',
        '20': '',
        'x': 'rule',
        '13': 7,
      }),
      {12: 'rule'},
    );
  });

  test('a node replays its mode only when it differs from the active one', () {
    const remembered = {12: 'rule', 20: 'global'};
    expect(nodeModeToRestore(remembered, 20, currentMode: 'rule'), 'global');
    expect(nodeModeToRestore(remembered, 20, currentMode: 'global'), isNull);
    expect(nodeModeToRestore(remembered, 99, currentMode: 'rule'), isNull);
  });
}
