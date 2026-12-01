// Part of `backup_write.dart`: route-document snapshot/restore helpers (isolate-backed).
part of '../backup_write.dart';

// The route-document work of an export/restore runs in a worker isolate
// (FlClash's backupTask pattern). The Isolate.run closures live in these tiny
// helpers on purpose: a closure shares its enclosing scope's Context — and the
// callers' scope holds the BackupDatabase whose DynamicLibrary cannot cross an
// isolate boundary. Here the scope is exactly the primitive parameters.

Future<List<Map<String, Object?>>> _readGlobalRouteRowsOffUi(
  String databasePath,
) =>
    // The timeout fallback is what widget tests ride (their fake clock cannot
    // complete a real isolate future) and what a wedged isolate degrades to.
    Isolate.run(() => _readGlobalRouteRows(databasePath)).timeout(
      const Duration(seconds: 2),
      onTimeout: () => _readGlobalRouteRows(databasePath),
    );

/// The one global table: a container without the document is an empty table.
/// Legacy per-profile route documents are ignored.
List<Map<String, Object?>> _readGlobalRouteRows(String databasePath) {
  final docs = RouteDocuments(
    Directory(documentsDirFromDatabasePath(databasePath)),
  );
  return docs.readTable('global_route_rules');
}

Future<void> _restoreRouteDocumentsOffUi(
  String databasePath,
  List<Map<String, Object?>> globalRules,
) =>
    Isolate.run(() => _restoreRouteDocuments(databasePath, globalRules))
        .timeout(
          const Duration(seconds: 2),
          onTimeout: () => _restoreRouteDocuments(databasePath, globalRules),
        );

void _restoreRouteDocuments(
  String databasePath,
  List<Map<String, Object?>> globalRules,
) {
  RouteDocuments(Directory(documentsDirFromDatabasePath(databasePath)))
      .restore(globalRules: globalRules);
}

RouteDocuments _routeDocumentsAt(String databasePath) =>
    RouteDocuments(Directory(documentsDirFromDatabasePath(databasePath)));

Future<RouteDocumentsSnapshot> _snapshotRouteDocumentsOffUi(
  String databasePath,
) => Isolate.run(() => _routeDocumentsAt(databasePath).snapshot()).timeout(
  const Duration(seconds: 2),
  onTimeout: () => _routeDocumentsAt(databasePath).snapshot(),
);

/// Puts a captured route-document set back; the note it returns rides the
/// restore's error text. Never throws: a rollback failure is reported, because
/// the original failure is the one the user must read first.
Future<String> _restoreRouteSnapshotOffUi(
  String databasePath,
  RouteDocumentsSnapshot snapshot,
) async {
  try {
    return await Isolate.run(
      () => _routeDocumentsAt(databasePath).restoreSnapshot(snapshot),
    ).timeout(
      const Duration(seconds: 2),
      onTimeout: () =>
          _routeDocumentsAt(databasePath).restoreSnapshot(snapshot),
    );
  } on Object catch (error) {
    return 'The previous route documents could not be restored ($error); the '
        'restored routes are still in place.';
  }
}
