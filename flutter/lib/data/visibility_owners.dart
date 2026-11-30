import '../box_types.dart' show BoxData;

/// Ref-counted visibility state extracted from [BoxController], with no
/// dispatch or notification behavior of its own.
class VisibilityOwners {
  final Map<BoxData, Set<Object>> _data = {};
  final Set<Object> _groups = {};

  bool dataVisible(BoxData data) => _data[data]?.isNotEmpty == true;
  Iterable<BoxData> get dataKeys => _data.keys;
  bool get groupsVisible => _groups.isNotEmpty;

  /// Ref-counted counterpart of the former `setDataVisible`; returns whether
  /// visibility flipped (0 <-> 1).
  bool setData(BoxData data, Object owner, bool visible) {
    // Keep putIfAbsent on the false path too: the ready replay iterates every
    // key that ever saw a request, even a request that made nothing visible.
    final owners = _data.putIfAbsent(data, () => <Object>{});
    final was = owners.isNotEmpty;
    if (visible) {
      owners.add(owner);
    } else {
      owners.remove(owner);
    }
    return was != owners.isNotEmpty;
  }

  /// Ref-counted counterpart of the former `setGroupsVisible`; returns
  /// whether visibility flipped.
  bool setGroup(Object owner, bool visible) {
    final was = _groups.isNotEmpty;
    if (visible) {
      _groups.add(owner);
    } else {
      _groups.remove(owner);
    }
    return was != _groups.isNotEmpty;
  }
}
