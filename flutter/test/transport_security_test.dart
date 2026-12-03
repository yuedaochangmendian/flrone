// S-01 / SECD-1: the cleartext policy's local-network exception.
//
// The opt-in exists so a user can reach a subscription or WebDAV server on
// their own machine or LAN over plain http. The unspecified addresses are not a
// remote destination at all: `0.0.0.0` and `::` mean "any interface" to a
// *listener*, and as a destination the platform picks something else entirely.
// The opt-in must not cover them, and `0/8` ("this network") is excluded with
// them — neither is a private network, so neither justifies sending cleartext.

import 'package:flrone/services/transport_security.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SECD-1: isLocalNetworkHost', () {
    test('the unspecified addresses are not local destinations', () {
      // The IPv4 unspecified address, and the 0/8 "this network" range with it.
      expect(isLocalNetworkHost('0.0.0.0'), isFalse);
      expect(isLocalNetworkHost('0.1.2.3'), isFalse);
      // The IPv6 unspecified address and its IPv4-mapped spelling.
      expect(isLocalNetworkHost('::'), isFalse);
      expect(isLocalNetworkHost('::ffff:0.0.0.0'), isFalse);
    });

    test('loopback, private and link-local literals stay allowed', () {
      for (final host in <String>[
        'localhost',
        'sub.localhost',
        '127.0.0.1',
        '127.1.2.3',
        '::1',
        '10.1.2.3',
        '172.16.0.1',
        '172.31.255.254',
        '192.168.1.5',
        '169.254.1.1',
        '100.64.0.1',
        'fc00::1',
        'fd12:3456:789a::1',
        '::ffff:192.168.1.5',
        '::ffff:10.0.0.1',
      ]) {
        expect(isLocalNetworkHost(host), isTrue, reason: host);
      }
    });

    test('public literals, names and empty input stay rejected', () {
      for (final host in <String>[
        '',
        '   ',
        'example.com',
        '8.8.8.8',
        '1.1.1.1',
        '172.32.0.1',
        '2001:db8::1',
        '2001:4860:4860::8888',
      ]) {
        expect(isLocalNetworkHost(host), isFalse, reason: host);
      }
    });
  });

  group('SECD-1: cleartextPolicyError', () {
    test('the opt-in does not cover the unspecified addresses', () {
      expect(
        cleartextPolicyError(
          Uri.parse('http://0.0.0.0:8080/sub'),
          allowLocalNetwork: true,
        ),
        cleartextHostRejected,
      );
      expect(
        cleartextPolicyError(
          Uri.parse('http://[::]:8080/sub'),
          allowLocalNetwork: true,
        ),
        cleartextHostRejected,
      );
    });

    test('the opt-in still covers a loopback/private literal', () {
      expect(
        cleartextPolicyError(
          Uri.parse('http://127.0.0.1:8080/sub'),
          allowLocalNetwork: true,
        ),
        isNull,
      );
      expect(
        cleartextPolicyError(
          Uri.parse('http://192.168.1.5/sub'),
          allowLocalNetwork: true,
        ),
        isNull,
      );
    });

    test('https is unaffected by the host rule', () {
      // No opt-in needed, and an unspecified host cannot make https plaintext.
      expect(cleartextPolicyError(Uri.parse('https://0.0.0.0/sub')), isNull);
      expect(
        cleartextPolicyError(Uri.parse('https://example.com/sub')),
        isNull,
      );
    });
  });
}
