import '../box_types.dart';

/// The catalog half of the controller's state: the profiles/groups rows and
/// the Proxies page's node-rows cache, split out as the next vertical slice of
/// real state separation. The controller keeps the event dispatch and
/// selection publication; this class owns only the data and its merge rules.
class BoxCatalogState {
  List<Json> configurations = [];
  List<Json> groups = [];
  bool groupsReceived = false;

  /// One non-empty rows snapshot keyed by the `state` aspect revision. The
  /// outbound picker's node catalog is the largest bridge payload and is
  /// opened repeatedly while profiles/groups stay untouched.
  List<Json>? groupNodesCache;
  int groupNodesCacheRevision = -1;

  void replaceConfigurations(List<Json> rows) => configurations = rows;

  void seedGroups(List<Json> rows) {
    groups = rows;
    groupsReceived = true;
  }

  /// The group rows, whole. Both shapes land here: the counts-only map every
  /// other screen renders, and the encoded node rows the Proxies screen asks
  /// for via `groups.visible`.
  void applyGroups(List<Json> incoming) {
    // `ready` and the hidden pump carry counts with `items: []`; replacing the
    // rows wholesale made the Proxies page paint "No results" for a frame when
    // it came back to the foreground. Keep the previous rows only while the
    // count still describes them: a changed node count (a refresh) has no valid
    // rows to keep and must wait for the bulk frame instead.
    final previous = {
      for (final group in groups) group['tag']?.toString(): group,
    };
    final next = <Json>[];
    for (final group in incoming) {
      final tag = group['tag']?.toString();
      final count = (group['nodeCount'] as num? ?? 0).toInt();
      final items = group['items'];
      final priorItems = previous[tag]?['items'];
      if (count > 0 &&
          items is List &&
          items.isEmpty &&
          priorItems is List &&
          priorItems.length == count) {
        next.add({...group, 'items': priorItems});
      } else {
        next.add(group);
      }
    }
    groups = next;
    groupsReceived = true;
  }

  void invalidateGroupNodes() {
    groupNodesCache = null;
    groupNodesCacheRevision = -1;
  }

  void clearCaches() {
    groupNodesCache = null;
    groupNodesCacheRevision = -1;
  }
}
