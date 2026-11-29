import 'package:flrone/pages/node_json_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the strip offer covers field refusals only', () {
    const offered = [
      'stored future field not ported yet: future',
      'stored field not ported yet: future',
      'stored tls field not ported yet: future',
      'stored openvpn field not ported yet: servers.future',
      'stored openconnect field not ported yet: tls.future',
      'stored wireguard field not ported yet: peers[0].future',
      'transport field not ported yet: future',
      'multiplex field not ported yet: future',
      'multiplex.brutal field not ported yet: future',
      'hysteria2 obfs field not ported yet: future',
      'tls field not ported yet: utls',
    ];
    for (final message in offered) {
      expect(isUnsupportedStoredRefusal(message), isTrue, reason: message);
    }
    // Stripping cannot repair these, so the dialog must not be offered.
    const notOffered = [
      'multiplex is not an object',
      'stored tls block is not an object',
      'stored type "future" is not supported by the Go normalizer',
      'stored openvpn field has unsupported value: server',
      'transport fields on a plain TCP link',
      'The content must describe exactly one node',
      '',
    ];
    for (final message in notOffered) {
      expect(isUnsupportedStoredRefusal(message), isFalse, reason: message);
    }
  });
}
