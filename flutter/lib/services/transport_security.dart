// S-01: one cleartext policy for both Dart HTTP clients, mirroring the Android
// side (SubscriptionTransportPolicy + network_security_config). Dart's
// HttpClient is NOT governed by Android's network security config, so the
// check has to happen here before any request is opened.
//
// Default is HTTPS only. Plain http is accepted only when the caller passes an
// explicit opt-in AND the target is a loopback/private-network literal; a
// credential in the URL or in a header is never sent over cleartext.

import 'dart:io';

/// Fixed, URL-free messages: an exception text must never carry a token.
const String cleartextRequiresHttps = 'HTTPS is required for this connection';
const String cleartextOptInRequired =
    'Cleartext HTTP needs an explicit local-network opt-in';
const String cleartextHostRejected =
    'Cleartext HTTP is only allowed for loopback or private network hosts';
const String cleartextUserInfoRejected =
    'Credentials cannot be sent over a cleartext connection';

/// Headers that must not leave the device on a plaintext request. Device
/// identifiers are included: they identify the installation as surely as a
/// token does. Mirrors Kotlin's SubscriptionTransportPolicy.
const Set<String> cleartextSensitiveHeaders = <String>{
  'authorization',
  'proxy-authorization',
  'cookie',
  'set-cookie',
  'x-api-key',
  'x-hwid',
  'x-device-os',
  'x-ver-os',
  'x-device-model',
};

/// Removes credential/device-identifying headers for a cleartext hop.
Map<String, String> withoutCleartextHeaders(Map<String, String> headers) =>
    Map<String, String>.from(headers)..removeWhere(
      (key, _) => cleartextSensitiveHeaders.contains(key.toLowerCase()),
    );

/// Whether [host] is a loopback/private/link-local IP literal or `localhost`.
///
/// DNS names are deliberately not resolved here: a name that resolves to a
/// private address later would be a DNS-rebinding surface. Only literals get
/// the local-network exception.
///
/// SECD-1: the unspecified addresses (`0.0.0.0`, `::`, and their IPv4-mapped
/// `::ffff:0.0.0.0` spelling) are explicitly *not* local. They are never a
/// remote destination — a client that dials them reaches whatever the platform
/// decides — so the opt-in exception must not cover them. `0/8` ("this
/// network") is excluded with them for the same reason.
bool isLocalNetworkHost(String host) {
  final normalized = host.trim().toLowerCase();
  if (normalized.isEmpty) return false;
  if (normalized == 'localhost' || normalized.endsWith('.localhost')) {
    return true;
  }
  final address = InternetAddress.tryParse(normalized);
  if (address == null) return false;
  final raw = address.rawAddress;
  if (_isUnspecifiedAddress(raw)) return false;
  if (address.isLoopback || address.isLinkLocal) return true;
  if (address.type == InternetAddressType.IPv4) {
    if (raw.length < 4) return false;
    return _privateIpv4(raw[0], raw[1]);
  }
  if (raw.length == 16) {
    // IPv4-mapped IPv6 (::ffff:a.b.c.d) inherits the IPv4 decision.
    if (_isIpv4Mapped(raw)) {
      return _privateIpv4(raw[12], raw[13]);
    }
    // fc00::/7 unique local addresses.
    if ((raw[0] & 0xfe) == 0xfc) return true;
  }
  return false;
}

/// `0.0.0.0` (4 raw bytes) or `::` (16 raw bytes), plus the IPv4-mapped
/// spelling `::ffff:0.0.0.0` that embeds the IPv4 unspecified address.
bool _isUnspecifiedAddress(List<int> raw) {
  if (raw.every((byte) => byte == 0)) return true;
  return raw.length == 16 &&
      _isIpv4Mapped(raw) &&
      raw[12] == 0 &&
      raw[13] == 0 &&
      raw[14] == 0 &&
      raw[15] == 0;
}

/// Whether the 16-byte address is `::ffff:a.b.c.d` (RFC 4291 §2.5.5.2).
bool _isIpv4Mapped(List<int> raw) {
  for (var i = 0; i < 10; i++) {
    if (raw[i] != 0) return false;
  }
  return raw[10] == 0xff && raw[11] == 0xff;
}

bool _privateIpv4(int a, int b) =>
    a == 10 ||
    a == 127 ||
    (a == 172 && b >= 16 && b <= 31) ||
    (a == 192 && b == 168) ||
    (a == 169 && b == 254) ||
    (a == 100 && b >= 64 && b <= 127);

/// Returns a fixed rejection reason, or null when [uri] may be opened with
/// [allowLocalNetwork] describing the caller's explicit opt-in.
String? cleartextPolicyError(Uri uri, {bool allowLocalNetwork = false}) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') return null;
  if (scheme != 'http') return 'Unsupported transport scheme';
  if (uri.userInfo.isNotEmpty) return cleartextUserInfoRejected;
  if (!allowLocalNetwork) return cleartextOptInRequired;
  return isLocalNetworkHost(uri.host) ? null : cleartextHostRejected;
}
