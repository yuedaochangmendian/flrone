import 'package:flutter_test/flutter_test.dart';
import 'package:flrone/data/dns_presets.dart';

void main() {
  test('the Yixuan reF1nd DNS preset carries the structured settings', () {
    expect(dnsPresets, isNotEmpty);
    final preset = dnsPresets.first;
    expect(preset.name, 'Yixuan reF1nd DNS');
    expect(preset.values['remoteDns'], 'https://dns.google/dns-query');
    expect(preset.values['directDns'], 'https://dns.alidns.com/dns-query');
    expect(preset.values['remoteDnsDisableIpv6'], isTrue);
    expect(preset.values['directDnsDisableIpv6'], isFalse);
    expect(preset.values['enableDnsRouting'], isTrue);
    expect(preset.values['fakeDns'], isTrue);
    expect(preset.values['fakeipDisableIpv6'], isTrue);
    expect(preset.values['dnsUseHosts'], isTrue);
    expect(preset.values['dnsPredefinedEnable'], isTrue);
    expect(
      preset.values['dnsPredefinedRules'],
      containsAll(<String>[
        '223.5.5.5 dns.alidns.com',
        '223.6.6.6 dns.alidns.com',
        '8.8.8.8 dns.google',
        '8.8.4.4 dns.google',
      ]),
    );
    expect(preset.values['dnsFinalOut'], 'direct');
    expect(preset.values['dnsPersistCache'], isTrue);
    expect(preset.values['dnsCacheCapacity'], 4096);
    expect(preset.values['dnsQueryTimeout'], '2s');
    expect(preset.values['dnsReverseMapping'], isFalse);
  });
}
