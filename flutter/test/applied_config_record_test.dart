// The A15 accepted-build record on its own: the host is a minimal fake, so the
// read/validate/clear/write rules and their best-effort error handling can be
// checked without building a KernelService or any FFI driver.

import 'dart:async';

import 'package:flrone/core/applied_config_record.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flutter_test/flutter_test.dart';

/// One recorded `KernelHost.call`, kept whole so argument shapes are assertable.
class _Call {
  _Call(this.method, this.args);

  final String method;
  final Map<String, dynamic>? args;

  @override
  String toString() => '$method($args)';
}

class _Host implements KernelHost {
  _Host({this.fingerprint, this.record, this.error});

  /// What `config.fingerprint` answers.
  Object? fingerprint;

  /// What `config.appliedGet` answers (the record envelope).
  Object? record;

  /// When set, every call throws instead of answering.
  Object? error;

  final calls = <_Call>[];

  @override
  Future<dynamic> call(String method, [Map<String, dynamic>? args]) async {
    calls.add(_Call(method, args));
    if (error != null) throw error!;
    switch (method) {
      case 'config.fingerprint':
        return fingerprint;
      case 'config.appliedGet':
        return record;
      default:
        return null;
    }
  }

  @override
  Map<String, dynamic> get dashboard => const {};

  @override
  List<Map<String, dynamic>> get configurations => const [];

  List<String> get methods => calls.map((call) => call.method).toList();
}

Map<String, dynamic> _options() => <String, dynamic>{
  'coreConfig': '{"a":1}',
  'involvedProfileIds': <int>[1],
};

Map<String, dynamic> _record(
  String fingerprint,
  Map<String, dynamic> options,
) => <String, dynamic>{'fingerprint': fingerprint, 'options': options};

void main() {
  group('AppliedConfigRecord.fingerprint', () {
    test('returns a non-empty answer from the host', () async {
      final host = _Host(fingerprint: 'fp-1');
      final record = AppliedConfigRecord(host: host, note: (_) {});

      expect(await record.fingerprint(), 'fp-1');
      expect(host.methods, ['config.fingerprint']);
    });

    test('an empty or absent answer is no fingerprint', () async {
      for (final answer in <Object?>[null, '']) {
        final host = _Host(fingerprint: answer);
        final notes = <String>[];
        final record = AppliedConfigRecord(host: host, note: notes.add);

        expect(await record.fingerprint(), isNull);
        expect(notes, isEmpty, reason: 'a missing stamp is not an error');
      }
    });

    test('a host failure is noted and swallowed', () async {
      final host = _Host(error: StateError('channel down'));
      final notes = <String>[];
      final record = AppliedConfigRecord(host: host, note: notes.add);

      expect(await record.fingerprint(), isNull);
      expect(notes, [
        'applied config: no fingerprint: Bad state: channel down',
      ]);
    });

    test('a host that never answers is bounded by timeout', () async {
      final host = _Host();
      host.fingerprint = Completer<String>().future;
      final notes = <String>[];
      final record = AppliedConfigRecord(
        host: host,
        note: notes.add,
        timeout: const Duration(milliseconds: 10),
      );

      expect(await record.fingerprint(), isNull);
      expect(notes, hasLength(1));
      expect(notes.single, contains('no fingerprint'));
      expect(notes.single, contains('TimeoutException'));
    });
  });

  group('AppliedConfigRecord.accepted', () {
    test('no record yields null', () async {
      final host = _Host(record: null);
      final notes = <String>[];
      final record = AppliedConfigRecord(host: host, note: notes.add);

      expect(await record.accepted('fp-1'), isNull);
      expect(host.methods, ['config.appliedGet']);
      expect(notes, isEmpty);
    });

    test('a record for other inputs is ignored', () async {
      final host = _Host(record: _record('fp-other', _options()));
      final notes = <String>[];
      final record = AppliedConfigRecord(host: host, note: notes.add);

      expect(await record.accepted('fp-1'), isNull);
      expect(notes, isEmpty);
    });

    test('incomplete options are rejected with a note', () async {
      final incomplete = <Map<String, dynamic>>[
        Map<String, dynamic>.from(_options())..remove('coreConfig'),
        Map<String, dynamic>.from(_options())..['coreConfig'] = '',
        Map<String, dynamic>.from(_options())..['involvedProfileIds'] = 'x',
      ];
      for (final options in incomplete) {
        final host = _Host(record: _record('fp-1', options));
        final notes = <String>[];
        final record = AppliedConfigRecord(host: host, note: notes.add);

        expect(await record.accepted('fp-1'), isNull);
        expect(notes, [
          'applied config: the stored options are incomplete; rebuilding',
        ]);
      }
    });

    test('a complete matching record is reused', () async {
      final options = _options();
      final host = _Host(record: _record('fp-1', options));
      final notes = <String>[];
      final record = AppliedConfigRecord(host: host, note: notes.add);

      expect(await record.accepted('fp-1'), options);
      expect(notes, [
        'applied config: the inputs are unchanged; reusing the accepted build',
      ]);
    });

    test('a host failure is noted and swallowed', () async {
      final host = _Host(error: StateError('channel down'));
      final notes = <String>[];
      final record = AppliedConfigRecord(host: host, note: notes.add);

      expect(await record.accepted('fp-1'), isNull);
      expect(notes, ['applied config: no record: Bad state: channel down']);
    });
  });

  group('AppliedConfigRecord.clear / store', () {
    test('call the host methods with the expected arguments', () async {
      final host = _Host();
      final record = AppliedConfigRecord(host: host, note: (_) {});
      final options = _options();

      await record.clear();
      await record.store('fp-1', options);

      expect(host.calls.map((call) => call.method).toList(), [
        'config.appliedClear',
        'config.appliedSet',
      ]);
      expect(host.calls[0].args, isNull);
      expect(host.calls[1].args, {'fingerprint': 'fp-1', 'options': options});
    });

    test('host failures are noted, never thrown', () async {
      for (final method in <String>['clear', 'store']) {
        final host = _Host(error: StateError('channel down'));
        final notes = <String>[];
        final record = AppliedConfigRecord(host: host, note: notes.add);

        if (method == 'clear') {
          await record.clear();
        } else {
          await record.store('fp-1', _options());
        }
        expect(notes, hasLength(1));
        expect(
          notes.single,
          contains(
            method == 'clear'
                ? 'the record was not cleared'
                : 'the record was not written',
          ),
        );
        expect(notes.single, contains('channel down'));
      }
    });
  });

  test('isCompleteAppliedOptions is usable from the new file', () {
    final complete = _options();
    expect(isCompleteAppliedOptions(complete), isTrue);
    expect(
      isCompleteAppliedOptions(
        Map<String, dynamic>.from(complete)..remove('routeId'),
      ),
      isTrue,
      reason: 'routeId was retired; requiring it disabled A15 reuse',
    );
    expect(
      isCompleteAppliedOptions(
        Map<String, dynamic>.from(complete)..remove('coreConfig'),
      ),
      isFalse,
    );
    expect(
      isCompleteAppliedOptions(
        Map<String, dynamic>.from(complete)..['coreConfig'] = '',
      ),
      isFalse,
    );
    expect(
      isCompleteAppliedOptions(
        Map<String, dynamic>.from(complete)..['involvedProfileIds'] = 'x',
      ),
      isFalse,
    );
  });
}
