// Part of `backup_write.dart`: route-document snapshot/restore helpers (isolate-backed).
part of '../backup_write.dart';

// The route-document work of an export/restore runs in a worker isolate
// (FlClash's backupTask pattern). The Isolate.run closures live in these tiny
// helpers on purpose: a closure shares its enclosing scope's Context — and the
// callers' scope holds the BackupDatabase whose DynamicLibrary cannot cross an
// isolate boundary. Here the scope is exactly the primitive parameters.

Future<List<Map<String, Object?>>> _readRouteObjectRowsOffUi(
  String databasePath,
) =>
    // The timeout fallback is what widget tests ride (their fake clock cannot
    // complete a real isolate future) and what a wedged isolate degrades to.
    Isolate.run(() => _readRouteObjectRows(databasePath)).timeout(
      const Duration(seconds: 2),
      onTimeout: () => _readRouteObjectRows(databasePath),
    );

/// The native route document as one row; a missing document is an empty set.
List<Map<String, Object?>> _readRouteObjectRows(String databasePath) {
  final docs = RouteDocuments(
    Directory(documentsDirFromDatabasePath(databasePath)),
  );
  return docs.readTable(routeObjectDocumentTable);
}

Future<void> _restoreRouteObjectOffUi(
  String databasePath,
  List<Map<String, Object?>> routeObject,
) => Isolate.run(() => _restoreRouteObject(databasePath, routeObject)).timeout(
  const Duration(seconds: 2),
  onTimeout: () => _restoreRouteObject(databasePath, routeObject),
);

void _restoreRouteObject(
  String databasePath,
  List<Map<String, Object?>> routeObject,
) {
  RouteDocuments(Directory(documentsDirFromDatabasePath(databasePath)))
      .restore(routeObject: routeObject);
}

RouteDocuments _routeDocumentsAt(String databasePath) =>
    RouteDocuments(Directory(documentsDirFromDatabasePath(databasePath)));

Future<RouteDocumentsSnapshot> _snapshotRouteDocumentsOffUi(
  String databasePath,
) => Isolate.run(() => _routeDocumentsAt(databasePath).snapshot()).timeout(
  const Duration(seconds: 2),
  onTimeout: () => _routeDocumentsAt(databasePath).snapshot(),
);

/// Puts a captured route document back; the note it returns rides the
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
    return 'The previous route document could not be restored ($error); the '
        'restored routes are still in place.';
  }
}
