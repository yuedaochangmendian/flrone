// The in-process stand-in for the S6 document owner, used when a test injects
// a [ConfigurationStoreSource] but no document relay. Production never reaches
// this file (main.dart supplies neither seam); it stays under lib/ because a
// package cannot import its own test/ directory.
//
// Kept out of box.dart so the controller stays wiring-only: this file holds the
// one piece of test-seam behaviour that runs real document ops, and it is the
// only place that maps the relay envelope onto [ConfigurationDocumentService].
//
// Host seams route back through the controller so a test still observes
// data.refresh / revision.edit / sort.reposition as bridge traffic. The
// URL-edit refresh hook has no host arm any more: it is the UI engine's
// subscription runtime or a no-op.
import 'configuration_store.dart'
    show ConfigurationRow, NodeRow, ProfilesDocument;
import 'configuration_store_source.dart'
    show AppliedProfilesDocument, ConfigurationStoreSource;
import 'configuration_document_service.dart' show ConfigurationDocumentService;
import '../box_types.dart' show Json;

/// The host callback the loopback needs. In box.dart this is the controller's
/// [call]; the two narrow `profiles.platform` side effects (sort.reposition /
/// revision.edit) go through it.
typedef LoopbackCall = Future<dynamic> Function(String method, [Json? args]);

/// Builds the relay function. Signature and behaviour mirror the previous
/// `BoxController._loopbackDocumentRelay`; the caller passes its own host
/// seams (see box.dart's constructor fallback).
Future<dynamic> Function(String method, Map<String, dynamic> args)
buildLoopbackDocumentRelay(
  ConfigurationStoreSource source, {
  required LoopbackCall call,
  required Future<String> Function() readDefaultGroupName,
}) {
  Future<dynamic> platform(String op, [Json payload = const {}]) =>
      call('profiles.platform', {'op': op, 'payload': payload});
  final owner = ConfigurationDocumentService(
    storeSource: source,
    refreshCatalog: () async {
      try {
        await call('data.refresh');
      } catch (_) {}
    },
    repositionTestResults: (groupId) async =>
        platform('sort.reposition', {'id': groupId}),
    beginGroupEdit: (groupId) async =>
        platform('revision.edit', {'id': groupId}),
    // The URL-edit refresh enqueue lives in the UI engine's subscription
    // runtime; this in-process relay has no queue, so the hook is an explicit
    // no-op (the resume catch-up covers the next foreground).
    rescheduleSubscriptions: (groupId) async {},
    readDefaultGroupName: readDefaultGroupName,
  );
  return (method, args) async {
    switch (method) {
      case 'configurationWrite':
        return await owner.write(
          (args['id'] as num?)?.toInt() ?? 0,
          args['revision'] as String?,
          '${args['content'] ?? ''}',
        );
      case 'configurationClearTestResults':
        await owner.clearTestResults((args['id'] as num?)?.toInt() ?? 0);
        return true;
      case 'nodeReorder':
        await owner.reorderNodes((args['groupId'] as num?)?.toInt() ?? 0, [
          for (final id in (args['ids'] as List? ?? const []))
            (id as num).toInt(),
        ]);
        return true;
      case 'configurationReorder':
        await owner.reorderGroups([
          for (final id in (args['ids'] as List? ?? const []))
            (id as num).toInt(),
        ]);
        return true;
      case 'configurationNodeList':
        return await owner.nodeList();
      case 'autoSelectorSave':
        final values = args['value'] is Map
            ? Map<String, dynamic>.from(args['value'] as Map)
            : <String, dynamic>{};
        return await owner.autoSelectorSave(
          (args['id'] as num?)?.toInt() ?? 0,
          values,
        );
      case 'autoSelectorPin':
        return await owner.autoSelectorPin(
          (args['id'] as num?)?.toInt() ?? 0,
          (args['memberId'] as num?)?.toInt() ?? -1,
        );
      case 'autoSelectorCreate':
        return await owner.autoSelectorCreate(
          (args['groupId'] as num?)?.toInt(),
          args['name'] as String?,
        );
      case 'applyRestoredProfiles':
        final doc = AppliedProfilesDocument.parse(args['document'])!;
        await (await source.store()).replaceAll(
          ProfilesDocument(
            profiles: (doc.profiles ?? const []).map(NodeRow.fromJson).toList(),
            groups: (doc.groups ?? const [])
                .map(ConfigurationRow.fromJson)
                .toList(),
            nextProfileId: doc.nextProfileId ?? 1,
            nextGroupId: doc.nextGroupId ?? 1,
          ),
        );
        return true;
      default:
        throw UnsupportedError('loopback document relay has no op $method');
    }
  };
}
