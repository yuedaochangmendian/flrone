// FD-02 (WS-P2-12): the newest-intent guard. A revision-ticket read failure
// must never be silently judged "stale" — that discarded a fully downloaded
// body with no diagnosis. Kept in its own file using only the pre-fix API
// surface, so the behavioural reverse verification (stash the fix, run these
// tests on the old service) compiles and fails for the right reason.
//
// The gateway stub is deliberately minimal: no document, no reconcile — the
// guard decision happens before the apply in every scenario here.

import 'package:flrone/data/configuration_store.dart'
    show ConfigurationRow, NodeRow;
import 'package:flrone/services/subscription_refresh.dart';
import 'package:flrone/services/subscription_transport.dart'
    show SubscriptionFetchResult, SubscriptionMetadata;
import 'package:flutter_test/flutter_test.dart';

/// A gateway stub that counts applies; the guard runs before any of them.
class _CountingGateway implements SubscriptionDocumentGateway {
  _CountingGateway(this.group);

  final ConfigurationRow? group;
  int applyCalls = 0;

  @override
  Future<ConfigurationRow?> groupByGid(int gid) async => group;

  @override
  Future<List<NodeRow>> membersOfGroup(int gid) async => const <NodeRow>[];

  @override
  Future<String> identityJsonOf(NodeRow row) async => '';

  @override
  Future<SubscriptionGatewayApplyResult> apply(
    SubscriptionGatewayApply request,
  ) async {
    applyCalls++;
    return const SubscriptionGatewayApplyResult();
  }

  @override
  Future<int> createSubscriptionGroup({
    required String name,
    required String url,
    required String subOptionsJson,
    bool autoUpdate = true,
  }) => throw UnimplementedError('not used here');

  @override
  Future<void> deleteSubscriptionGroup(int gid) async {}
}

SubscriptionFetchResult _fetched() => SubscriptionFetchResult(
  body: 'ss://example',
  headers: const <String, String>{},
  metadata: const SubscriptionMetadata(),
  fileName: '',
  statusCode: 200,
  finalUrl: 'https://example.com/sub',
);

SubscriptionImportResult _parsed() => SubscriptionImportResult(
  nodes: [
    SubscriptionImportNode(
      type: 'socks',
      name: 'A',
      json: '{"server":"1.1.1.1","server_port":1080}',
      identity: '{"server":"1.1.1.1","server_port":1080}',
    ),
  ],
);

void main() {
  test(
    'a ticket read failure is retried, then reported, not judged stale',
    () async {
      final gateway = _CountingGateway(
        const ConfigurationRow(id: 7, url: 'https://x', name: 'G'),
      );
      final errors = <String>[];
      var ticketCalls = 0;
      final service = SubscriptionRefreshService(
        gateway: gateway,
        intentTicketOf: (gid) async {
          ticketCalls++;
          throw StateError('revision read failed');
        },
        isCurrentIntent: (gid, ticket) async => true,
        fetcher: (url, {headers = const <String, String>{}}) async =>
            _fetched(),
        parser: (body) async => _parsed(),
        onError: (gid, message) => errors.add(message),
      );

      final result = await service.refresh(7, notifyErrors: true);

      // The old code answered `stale` here: a fully downloaded body was
      // silently discarded because the ticket was null, and the error list
      // stayed empty.
      expect(result.outcome, SubscriptionRefreshOutcome.fetchFailed);
      expect(result.applied, isFalse);
      expect(result.error, contains('guard is unavailable'));
      expect(errors.single, contains('guard is unavailable'));
      expect(ticketCalls, 2, reason: 'one retry before giving up');
      expect(gateway.applyCalls, 0);
    },
  );

  test(
    'a transient ticket failure is retried and the refresh still applies',
    () async {
      final gateway = _CountingGateway(
        const ConfigurationRow(id: 7, url: 'https://x', name: 'G'),
      );
      var ticketCalls = 0;
      final service = SubscriptionRefreshService(
        gateway: gateway,
        intentTicketOf: (gid) async {
          ticketCalls++;
          if (ticketCalls == 1) throw StateError('host busy');
          return 7;
        },
        isCurrentIntent: (gid, ticket) async => ticket == 7,
        fetcher: (url, {headers = const <String, String>{}}) async =>
            _fetched(),
        parser: (body) async => _parsed(),
      );

      final result = await service.refresh(7);

      // On the old code the first failure already decided `stale` without
      // ever consulting the guard: applied would be false.
      expect(result.applied, isTrue);
      expect(ticketCalls, 2);
      expect(gateway.applyCalls, 1);
    },
  );

  test('a genuine lost race still answers stale through the guard', () async {
    final service = SubscriptionRefreshService(
      gateway: _CountingGateway(
        const ConfigurationRow(id: 7, url: 'https://x', name: 'G'),
      ),
      intentTicketOf: (gid) async => 3,
      isCurrentIntent: (gid, ticket) async => false,
      fetcher: (url, {headers = const <String, String>{}}) async => _fetched(),
      parser: (body) async => _parsed(),
    );

    final result = await service.refresh(7);

    expect(result.outcome, SubscriptionRefreshOutcome.stale);
    expect(result.applied, isFalse);
  });
}
