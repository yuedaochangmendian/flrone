// Shared fixtures for the tests that drive a selection through the Dart path:
// no Go dispatcher is present in a widget test, so the member is resolved from
// a memory-backed profiles document, mirrored into settings
// (`selection.mirror`), and the kernel rebuild follows.

import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flutter/services.dart';

import 'configuration_duty.dart';

/// The channel calls a selection produced, in order.
Iterable<MethodCall> selectionCalls(List<MethodCall> calls) =>
    calls.where((call) => dutyOp(call) == 'selection.mirror');

/// A memory-backed profiles document for the selection tests: the Dart path
/// resolves group/tag/node from it (ADR 0008 S4), not from the host.
Future<ConfigurationStoreSource> memorySelectionSource(
  Map<int, String> groups,
  Map<int, Map<int, String>> members,
) async {
  final store = ConfigurationStore(
    path: '/doc/profiles.json',
    fs: MemoryConfigurationStoreFs(),
  );
  await store.replaceAll(
    ProfilesDocument(
      groups: <ConfigurationRow>[
        for (final entry in groups.entries)
          ConfigurationRow(id: entry.key, name: entry.value),
      ],
      profiles: <NodeRow>[
        for (final group in members.entries)
          for (final node in group.value.entries)
            NodeRow(
              id: node.key,
              type: 'direct',
              name: node.value,
              gid: group.key,
            ),
      ],
    ),
  );
  return ConfigurationStoreSource(
    resolvePath: () async => {'path': '/app/databases/sager_net.db'},
    store: store,
  );
}
