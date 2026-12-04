// FD-06 (WS-P2-08): the document owner's first resolution is a shared future.
// Concurrent first calls that fail must all receive the ORIGINAL error, not a
// `_service!` null-check that masks why the document path never resolved.
//
// The owner is driven through its document-path seam only: no store, no
// channel, no migration wiring (the migrator seam defaults to no-op outcomes).

import 'package:flrone/data/configuration_document_owner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('concurrent first resolutions share the original failure', () async {
    final owner = ConfigurationDocumentOwner(
      () async => throw StateError('document.path is broken'),
    );
    final first = owner.service;
    final second = owner.service;

    final errors = <Object>[];
    for (final future in [first, second]) {
      try {
        await future;
        fail('the resolution should have failed');
      } on Object catch (error) {
        errors.add(error);
      }
    }

    expect(errors, hasLength(2));
    expect(
      errors.first,
      same(errors.last),
      reason: 'both callers await one shared future, so one error instance',
    );
    expect(errors.first, isA<StateError>());
    expect('${errors.first}', contains('document.path is broken'));
  });

  test('a failed resolution is evicted and the next call retries', () async {
    var calls = 0;
    final owner = ConfigurationDocumentOwner(() async {
      calls++;
      if (calls == 1) throw StateError('host not up yet');
      return <String, dynamic>{'directory': '/doc'};
    });

    await expectLater(owner.service, throwsStateError);
    final service = await owner.service;
    expect(calls, 2);
    expect(service.storeSource, isNotNull);
  });
}
