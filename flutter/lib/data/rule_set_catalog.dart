// The rule-set catalog, read from the rule-set directory in pure Dart.
//
// ADR 0005 phase 3: `routes.ruleSets` used to be a method-channel arm in
// `FlroneActions` that asked `RouteManager.catalog()` for the name -> URL map.
// That catalog is not route DATA (Go owns the route documents); it is a file
// fact: the `routeprofiles/srslist.h` file under filesDir, materialized by
// RouteRepo.ensureCatalog from the APK's bundled catalog (generated from
// bett-rules). Dart reaches the same file through the `data.path` fact the
// data plane already uses, so the channel arm is gone and this file is the reader.
//
// There is no writer here. `srslist.h` is materialized by Kotlin's
// RouteRepo.ensureCatalog / RuleSetCatalog.seedIfChanged (and shipped in the
// assets); this file only parses it. The parse and the search are ports of
// Kotlin `RuleSetCatalog`.

import 'dart:io';

import 'configuration_store_source.dart'
    show databaseLocationPath, filesLocationDir;

/// One `srslist.h` entry: a rule-set name and its `.srs` URL.
class RuleSetEntry {
  const RuleSetEntry(this.name, this.url);

  final String name;
  final String url;

  Map<String, Object?> toWire() => <String, Object?>{'name': name, 'url': url};
}

/// Matches `{"geosite-cn", "https://…"}` in an `srslist.h`. Equivalent to
/// Kotlin `RuleSetCatalog.ENTRY`; a single matcher over the whole text avoids
/// the native buffer copy `RegExp.allMatches` would make per entry on Android.
final RegExp _entryPattern = RegExp(r'\{\s*"([^"]+)"\s*,\s*"([^"]+)"\s*\}');

/// Parses one `srslist.h` body. A name seen twice keeps its first URL, matching
/// Kotlin `RuleSetCatalog`'s `LinkedHashMap` (order is insertion order).
List<RuleSetEntry> parseRuleSetCatalog(String text) {
  final seen = <String>{};
  final entries = <RuleSetEntry>[];
  for (final match in _entryPattern.allMatches(text)) {
    final name = match.group(1)!;
    if (!seen.add(name)) continue;
    entries.add(RuleSetEntry(name, match.group(2)!));
  }
  return entries;
}

/// Case-insensitive search ported from Kotlin `RuleSetCatalog.search`: exact
/// matches first, then prefixes, then substrings, each in catalog order.
///
/// [offset] pages the ordered matches: the picker appends one page per scroll
/// instead of loading the whole catalog up front.
List<RuleSetEntry> searchRuleSetCatalog(
  Iterable<RuleSetEntry> entries,
  String query,
  int limit, {
  int offset = 0,
}) {
  if (limit <= 0) return const <RuleSetEntry>[];
  final needle = query.trim().toLowerCase();
  final ordered = needle.isEmpty
      ? entries.toList()
      : () {
          final exact = <RuleSetEntry>[];
          final prefix = <RuleSetEntry>[];
          final contains = <RuleSetEntry>[];
          for (final entry in entries) {
            final name = entry.name.toLowerCase();
            if (name == needle) {
              exact.add(entry);
            } else if (name.startsWith(needle)) {
              prefix.add(entry);
            } else if (name.contains(needle)) {
              contains.add(entry);
            }
          }
          return <RuleSetEntry>[...exact, ...prefix, ...contains];
        }();
  return ordered.skip(offset < 0 ? 0 : offset).take(limit).toList();
}

/// Supplies the raw `srslist.h` text, or null when the runtime copy is absent.
/// Injectable so a test needs no filesystem.
typedef RuleSetTextReader = Future<String?> Function();

/// Reads and parses the rule-set catalog on demand. The catalog is re-read on
/// every search so an `ensureCatalog` that replaces `srslist.h` after an app
/// update is picked up without a restart; the file is small and the parse cheap.
class RuleSetCatalogSource {
  RuleSetCatalogSource({required RuleSetTextReader readText})
    : _readText = readText;

  final RuleSetTextReader _readText;

  Future<List<RuleSetEntry>> load() async {
    final text = await _readText();
    return parseRuleSetCatalog(text ?? '');
  }

  Future<Map<String, Object?>> search(
    String query,
    int limit, {
    int offset = 0,
  }) async {
    final entries = await load();
    final found = searchRuleSetCatalog(entries, query, entries.length);
    final page = found.skip(offset < 0 ? 0 : offset).take(limit).toList();
    return <String, Object?>{
      'total': entries.length,
      // Matches before paging, so the picker knows whether another page exists.
      'matched': found.length,
      'entries': page.map((entry) => entry.toWire()).toList(),
    };
  }
}

/// The production reader: `srslist.h` under the app's `routeprofiles/`
/// directory. The host names `filesDir` directly; a reply that predates the
/// key falls back to deriving it from the legacy database path.
Future<String?> readRuleSetCatalogText(
  Future<dynamic> Function() resolvePath,
) async {
  final reply = await resolvePath();
  final filesDir = filesLocationDir(reply);
  final String base;
  if (filesDir != null) {
    base = filesDir;
  } else {
    final path = databaseLocationPath(reply);
    if (path == null) return null;
    base = '${File(path).parent.parent.path}${Platform.pathSeparator}files';
  }
  final file = File(
    '$base${Platform.pathSeparator}routeprofiles'
    '${Platform.pathSeparator}srslist.h',
  );
  try {
    return await file.readAsString();
  } on FileSystemException {
    // No runtime copy yet. The host materializes the APK's bundled catalog
    // before it answers `data.path` (RouteRepo.ensureCatalog), so a fresh
    // install lists the bundled sets; this reader never writes, and a later
    // app update replaces the file through RuleSetCatalog.seedIfChanged. Only a
    // build without the bundled asset reaches here with nothing to show.
    return null;
  }
}
