/// Structured DNS presets for the DNS settings page.
///
/// The values are the authoritative settings rows the Go config builder reads
/// (see `SettingsSchema.kt` / `settings_defaults_table.go`); the retired
/// `dns_object` JSON surface is never used. Keep this list in sync with the
/// bundled route presets when the two halves describe one policy.
class DnsPreset {
  const DnsPreset(this.name, this.values);

  /// Translation key and option-sheet identifier.
  final String name;

  final Map<String, Object?> values;
}

/// The DNS half of YiXuanZX/rules' `sing-box_reF1nd.json`, expressed in
/// Flrone's structured settings:
///
/// - remote DNS is Google DoH (`https://dns.google/dns-query`), which the
///   builder attaches to the proxy outbound;
/// - direct DNS is AliDNS DoH (`https://dns.alidns.com/dns-query`);
/// - FakeDNS is on with the IPv6 family disabled (the template's fake-IP
///   range is IPv4-only);
/// - `hosts` is on and the predefined table carries the AliDNS/Google
///   bootstrap addresses (223.5.5.5/223.6.6.6 and 8.8.8.8/8.8.4.4);
/// - DNS routing is on, final direct, cache 4096 persisted, query timeout 2s;
/// - remote AAAA is answered empty and direct AAAA stays available.
const List<DnsPreset> dnsPresets = [
  DnsPreset('Yixuan reF1nd DNS', {
    'remoteDns': 'https://dns.google/dns-query',
    'remoteDnsDisableIpv6': true,
    'directDns': 'https://dns.alidns.com/dns-query',
    'directDnsDisableIpv6': false,
    'enableDnsRouting': true,
    'fakeDns': true,
    'fakeipDisableIpv6': true,
    'dnsUseHosts': true,
    'dnsPredefinedEnable': true,
    'dnsPredefinedRules': [
      '127.0.0.1 localhost',
      '223.5.5.5 dns.alidns.com',
      '223.6.6.6 dns.alidns.com',
      '8.8.8.8 dns.google',
      '8.8.4.4 dns.google',
    ],
    'dnsFinalOut': 'direct',
    'dnsPersistCache': true,
    'dnsCacheCapacity': 4096,
    'dnsQueryTimeout': '2s',
    'dnsReverseMapping': false,
  }),
];
