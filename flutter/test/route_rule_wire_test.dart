// The rule editor's wire round trip.
//
// `ruleToWire` renders the row that `saveGlobalRulesPatch` sends, and the kernel
// treats a column the payload omits as "keep what is stored": route_actions.go's
// `ruleRowFromWire` copies every column the client did not send from the previous
// row (`preserve`). A condition the user cleared is therefore only clearable when
// the wire row spells the empty value out — an omitted key is a no-op, not a
// deletion. These tests pin that spelling, and the identity keys the editor does
// not own but must echo back.

import 'package:flrone/pages/route_rule_editor_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ruleToWire', () {
    test('spells a cleared list as empty so the kernel overwrites the stored one', () {
      final rule = ruleFromWire(const <String, dynamic>{
        'id': 4,
        'name': 'CN',
        'type': 'custom',
        'action': 'route',
        'outbound_id': -2,
        'domain_json': <String>['example.com'],
        'rule_set_json': <String>['geoip-cn'],
      });
      expect(rule['domain'], <String>['example.com']);

      // What the editor leaves behind once the user deletes every line:
      // `_editLines` removes the key (`_set(key, null)`).
      final cleared = <String, dynamic>{...rule};
      cleared.remove('domain');
      cleared.remove('rule_set');

      final wire = ruleToWire(cleared);
      expect(
        wire['domain_json'],
        isEmpty,
        reason:
            'an omitted domain_json is preserved by the kernel, so the clear '
            'would never land',
      );
      expect(wire['rule_set_json'], isEmpty);
    });

    test('spells a cleared string and a switched-off toggle', () {
      final rule = ruleFromWire(const <String, dynamic>{
        'id': 5,
        'action': 'route',
        'outbound_id': -1,
        'tls_spoof': 'google',
        'invert': true,
        'ip_is_private': true,
      });
      expect(rule['tls_spoof'], 'google');

      // The user empties the text field and unchecks both toggles.
      final cleared = <String, dynamic>{
        ...rule,
        'tls_spoof': '',
        'invert': false,
        'ip_is_private': false,
      };

      final wire = ruleToWire(cleared);
      expect(wire['tls_spoof'], '');
      expect(wire['invert'], isFalse);
      expect(wire['ip_is_private'], isFalse);
    });

    test('carries every column the editor owns, not only the filled ones', () {
      final wire = ruleToWire(ruleFromWire(const <String, dynamic>{
        'name': 'empty',
      }));
      for (final key in ruleStringFields) {
        expect(wire, contains(key), reason: key);
      }
      for (final key in ruleListFields) {
        expect(wire, contains('${key}_json'), reason: key);
      }
      for (final key in ruleBoolFields) {
        expect(wire, contains(key), reason: key);
      }
    });

    test('echoes the id the patch has to name the row by', () {
      final wire = ruleToWire(ruleFromWire(const <String, dynamic>{
        'id': 9,
        'name': 'kept',
      }));
      expect(wire['id'], 9);
    });

    test('carries the kernel sniffer alias beside the stored list', () {
      final rule = ruleFromWire(const <String, dynamic>{
        'id': 11,
        'action': 'sniff',
        'sniffers_json': ['tls', 'http'],
        'sniffer': ['stale'],
      });
      expect(rule['sniffers'], ['tls', 'http']);
      final wire = ruleToWire(rule);
      expect(wire['sniffers_json'], ['tls', 'http']);
      expect(wire['sniffer'], ['tls', 'http']);
    });

    test('reads a sniffer alias when no stored column is present', () {
      final rule = ruleFromWire(const <String, dynamic>{
        'action': 'sniff',
        'sniffer': ['quic'],
      });
      expect(rule['sniffers'], ['quic']);
      expect(ruleToWire(rule)['sniffers_json'], ['quic']);
    });

    test('round-trips TLS spoof fields and keeps unknown wire keys', () {
      final rule = ruleFromWire(const <String, dynamic>{
        'id': 12,
        'action': 'route-options',
        'tls_spoof': 'google',
        'tls_spoof_method': 'wrong-sequence',
        'future_field': {'enabled': true},
      });
      final wire = ruleToWire(rule);
      expect(wire['tls_spoof'], 'google');
      expect(wire['tls_spoof_method'], 'wrong-sequence');
      expect(wire['future_field'], {'enabled': true});
    });
  });
}