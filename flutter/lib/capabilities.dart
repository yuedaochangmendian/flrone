/// What the host can actually answer.
///
/// The host advertises a manifest on `ready` and the navigation prunes itself from it, so a screen
/// whose backend does not exist is never drawn. The B-box-only screens (request capture, terminal,
/// remote sessions, reports, endpoints, taildrop) were deleted outright once their flags were the
/// only thing keeping them reachable.
///
/// An empty manifest means an unmodified host that knows nothing about capabilities, so nothing is
/// pruned in that case.
class BoxCapabilities {
  const BoxCapabilities(this.values);

  final Map<String, dynamic> values;

  static const empty = BoxCapabilities(<String, dynamic>{});

  factory BoxCapabilities.parse(Object? value) {
    if (value is Map) {
      return BoxCapabilities(<String, dynamic>{
        for (final entry in value.entries) '${entry.key}': entry.value,
      });
    }
    return empty;
  }

  bool get known => values.isNotEmpty;

  bool of(String capability) => !known || values[capability] == true;

  /// Value equality: the host hands a freshly parsed instance on every `ready`,
  /// and Riverpod compares a provider's value structurally. Without this every
  /// reconnect replaced the object while comparing unequal-by-identity, so a
  /// capability that appeared or disappeared never rebuilt the navigation that
  /// prunes itself from the manifest.
  @override
  bool operator ==(Object other) =>
      other is BoxCapabilities && _mapEquals(other.values, values);

  @override
  int get hashCode => Object.hashAllUnordered(
    values.entries.map((entry) => Object.hash(entry.key, entry.value)),
  );

  static bool _mapEquals(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }
}
