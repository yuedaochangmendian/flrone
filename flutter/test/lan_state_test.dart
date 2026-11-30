import 'package:flrone/data/lan_state.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mutable controller state plus the call/notify/report recorder. No
/// BoxController, kernel or platform channel is involved.
class _Harness {
  _Harness({
    bool remote = false,
    bool transitioning = false,
    bool running = true,
    int selected = 7,
    Future<dynamic> Function(String method, Map<String, dynamic>? args)? onCall,
  }) : remote = remote,
       transitioning = transitioning,
       running = running,
       selected = selected,
       _onCall = onCall {
    state = LanState(
      isDisposed: () => disposed,
      isRemote: () => this.remote,
      isTransitioning: () => this.transitioning,
      isRunning: () => this.running,
      selectedConfigurationId: () => this.selected,
      call: (method, [args]) async {
        calls.add((method, args));
        final handler = _onCall;
        return handler == null
            ? <String, dynamic>{}
            : await handler(method, args);
      },
      report: errors.add,
      notifyState: () => notifies++,
    );
  }

  late final LanState state;
  final Future<dynamic> Function(String method, Map<String, dynamic>? args)?
  _onCall;

  bool disposed = false;
  bool remote;
  bool transitioning;
  bool running;
  int selected;

  final calls = <(String, Map<String, dynamic>?)>[];
  final errors = <Object>[];
  int notifies = 0;

  Map<String, dynamic>? get lastArgs => calls.last.$2;
}

void main() {
  group('derived getters', () {
    test('addresses keeps only strings', () {
      final h = _Harness(
        remote: false,
        transitioning: false,
        running: true,
        selected: 7,
      );
      h.state.lan = const {
        'addresses': ['10.0.0.1', 42, null, '10.0.0.2'],
      };
      expect(h.state.addresses, ['10.0.0.1', '10.0.0.2']);
    });

    test('canSetProxy requires every local condition', () {
      final h = _Harness(
        remote: false,
        transitioning: false,
        running: true,
        selected: 7,
      );
      h.state.lan = {'canToggle': true, 'profileId': 7};
      expect(h.state.canSetProxy, isTrue);

      h.remote = true;
      expect(h.state.canSetProxy, isFalse);
      h.remote = false;

      h.transitioning = true;
      expect(h.state.canSetProxy, isFalse);
      h.transitioning = false;

      h.state.changing = true;
      expect(h.state.canSetProxy, isFalse);
      h.state.changing = false;

      h.state.lan = {'canToggle': false, 'profileId': 7};
      expect(h.state.canSetProxy, isFalse);

      h.state.lan = {'canToggle': true, 'profileId': 8};
      expect(h.state.canSetProxy, isFalse);
    });

    test('proxyEndpoints is empty when remote or not running', () {
      final bindings = [
        {
          'endpoints': ['10.0.0.1:7890'],
        },
      ];
      final h = _Harness(
        remote: false,
        transitioning: false,
        running: true,
        selected: 7,
      );
      h.state.lan = {'running': true, 'activeBindings': bindings};

      h.remote = true;
      expect(h.state.proxyEndpoints, isEmpty);
      h.remote = false;

      h.running = false;
      expect(h.state.proxyEndpoints, isEmpty);
      h.running = true;

      h.state.lan = {'running': false, 'activeBindings': bindings};
      expect(h.state.proxyEndpoints, isEmpty);
    });

    test('proxyEndpoints flattens and dedupes active bindings', () {
      final h = _Harness(
        remote: false,
        transitioning: false,
        running: true,
        selected: 7,
      );
      h.state.lan = {
        'running': true,
        'activeBindings': [
          {
            'endpoints': ['10.0.0.1:7890', 42, '10.0.0.2:7890'],
          },
          {
            'endpoints': ['10.0.0.1:7890', '10.0.0.3:7890'],
          },
        ],
      };
      expect(h.state.proxyEndpoints, [
        '10.0.0.1:7890',
        '10.0.0.2:7890',
        '10.0.0.3:7890',
      ]);
    });

    test(
      'copyText prefers a matching address, then an endpoint, then an address',
      () {
        final h = _Harness(
          remote: false,
          transitioning: false,
          running: true,
          selected: 7,
        );
        h.state.lan = {
          'addresses': ['10.0.0.1'],
          'running': true,
          'activeBindings': [
            {
              'endpoints': ['9.9.9.9:80', '10.0.0.1:7890'],
            },
          ],
        };
        expect(h.state.copyText, '10.0.0.1:7890');

        // IPv6 endpoints are bracketed; the address matcher accepts that shape too.
        h.state.lan = {
          'addresses': ['fe80::1'],
          'running': true,
          'activeBindings': [
            {
              'endpoints': ['9.9.9.9:80', '[fe80::1]:7890'],
            },
          ],
        };
        expect(h.state.copyText, '[fe80::1]:7890');

        h.state.lan = {
          'addresses': ['10.0.0.1'],
          'running': true,
          'activeBindings': [
            {
              'endpoints': ['9.9.9.9:80', '8.8.8.8:80'],
            },
          ],
        };
        expect(h.state.copyText, '9.9.9.9:80');

        h.state.lan = {
          'addresses': ['10.0.0.1', '10.0.0.2'],
        };
        expect(h.state.copyText, '10.0.0.1');

        h.state.lan = {};
        expect(h.state.copyText, isNull);
      },
    );
  });

  group('refresh', () {
    test('a map reply lands and notifies once', () async {
      final h = _Harness(
        onCall: (_, _) async => {
          'addresses': ['10.0.0.1'],
        },
      );
      await h.state.refresh();
      expect(h.calls.single.$1, 'dashboard.lan.refresh');
      expect(h.state.lan, {
        'addresses': ['10.0.0.1'],
      });
      expect(h.notifies, 1);
      expect(h.errors, isEmpty);
    });

    test('a call error is reported without landing or notifying', () async {
      final h = _Harness(onCall: (_, _) async => throw StateError('boom'));
      h.state.lan = {
        'addresses': ['10.0.0.1'],
      };
      await h.state.refresh();
      expect(h.errors.single, isA<StateError>());
      expect(h.errors.single.toString(), contains('boom'));
      expect(h.state.lan, {
        'addresses': ['10.0.0.1'],
      });
      expect(h.notifies, 0);
    });

    test('a disposed controller discards the reply', () async {
      final h = _Harness(
        onCall: (_, _) async => {
          'addresses': ['10.0.0.1'],
        },
      );
      h.disposed = true;
      await h.state.refresh();
      expect(h.calls, hasLength(1));
      expect(h.state.lan, isEmpty);
      expect(h.notifies, 0);
      expect(h.errors, isEmpty);
    });
  });

  group('setProxy', () {
    Map<String, dynamic> toggled() => {
      'canToggle': true,
      'profileId': 7,
      'revision': 'r1',
      'addresses': ['10.0.0.1'],
    };

    test('a disallowed toggle returns false without calling out', () async {
      final h = _Harness(
        remote: false,
        transitioning: false,
        running: true,
        selected: 7,
      );
      h.state.lan = toggled();
      h.remote = true;
      expect(await h.state.setProxy(true), isFalse);
      expect(h.calls, isEmpty);
      expect(h.notifies, 0);
      expect(h.errors, isEmpty);
    });

    test('a changed selection reports and returns false', () async {
      final h = _Harness(
        remote: false,
        transitioning: false,
        running: true,
        selected: 7,
      );
      h.state.lan = toggled();
      expect(await h.state.setProxy(true, profileId: 99), isFalse);
      expect(h.errors.single, isA<StateError>());
      expect(h.errors.single.toString(), contains('Selected profile changed'));
      expect(h.calls, isEmpty);
      expect(h.state.changing, isFalse);
      expect(h.notifies, 0);
    });

    test(
      'a successful set lands only when remote and selection are unchanged',
      () async {
        final h = _Harness(
          onCall: (_, _) async => {
            'enabled': true,
            'addresses': ['10.0.0.2'],
          },
        );
        h.state.lan = toggled();
        expect(
          await h.state.setProxy(true, port: 1080, revision: 'r2'),
          isTrue,
        );
        expect(h.calls.single.$1, 'dashboard.lan.set');
        expect(h.lastArgs, {
          'profileId': 7,
          'revision': 'r2',
          'enabled': true,
          'port': 1080,
        });
        expect(h.state.lan, {
          'enabled': true,
          'addresses': ['10.0.0.2'],
        });
        expect(h.state.changing, isFalse);
        expect(h.notifies, 2); // start + finally

        // Callbacks mutate their harness through a mutable holder so the check
        // still reads a distinct instance from `h`.
        final remoteHolder = <_Harness>[];
        final remoteHarness = _Harness(
          onCall: (_, _) async {
            remoteHolder.single.remote = true;
            return {'enabled': true};
          },
        );
        remoteHolder.add(remoteHarness);
        remoteHarness.state.lan = toggled();
        expect(await remoteHarness.state.setProxy(true), isTrue);
        expect(remoteHarness.state.lan, toggled());

        final switchedHolder = <_Harness>[];
        final switchedHarness = _Harness(
          onCall: (_, _) async {
            switchedHolder.single.selected = 8;
            return {'enabled': true};
          },
        );
        switchedHolder.add(switchedHarness);
        switchedHarness.state.lan = toggled();
        expect(await switchedHarness.state.setProxy(true), isTrue);
        expect(switchedHarness.state.lan, toggled());
      },
    );

    test('an omitted port stays absent from the call arguments', () async {
      final h = _Harness(onCall: (_, _) async => {'ok': true});
      h.state.lan = toggled();
      expect(await h.state.setProxy(false), isTrue);
      expect(h.lastArgs!.containsKey('port'), isFalse);
      expect(h.lastArgs!['revision'], 'r1');
    });

    test('a failed set reports, refreshes and returns false', () async {
      final h = _Harness(
        onCall: (method, _) async {
          if (method == 'dashboard.lan.set') throw StateError('offline');
          return {
            'addresses': ['10.0.0.9'],
          };
        },
      );
      h.state.lan = toggled();
      expect(await h.state.setProxy(true), isFalse);
      expect(h.calls.map((call) => call.$1), [
        'dashboard.lan.set',
        'dashboard.lan.refresh',
      ]);
      expect(h.errors.single.toString(), contains('offline'));
      expect(h.state.lan, {
        'addresses': ['10.0.0.9'],
      });
      expect(h.state.changing, isFalse);
      expect(h.notifies, 3); // start + refresh + finally
    });
  });
}
