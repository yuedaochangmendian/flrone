# dns_fakeip_scoped — scoped FakeIP A/B

Bridge key `dnsFakeipScoped`, settings row `dns_fakeip_scoped`: boolean, **default `false`**.

Wiring: `SettingsRegistry.kt` → `DataStore.kt` → `SettingsSchema.kt` → generated
`settings_schema.go`; the Go input layer reads it in `settings_defaults.go` and the
core-patch builder gates the DNS rules on it. Apply level is `Reload` (not
auto-restartable), so the flag can be flipped in an A/B without rebuilding the tunnel.

## Modes

- `false` (legacy): the builder emits the unconditional
  `query_type: [A, AAAA] → dns-fake` rule before every direct, proxy and site DNS
  rule. Output stays byte-identical to the frozen config-golden fixtures.
- `true` (scoped): direct-site and conditional/site DNS rules are evaluated first;
  proxy-rule sites get an explicit A/AAAA route to `dns-fake`; everything else falls
  through to `dns_final_out`. Explicit site DNS rules keep priority.

The FakeIP IPv6 range is additionally gated by
`!fakeip_disable_ipv6 && (!vpnMode || vpn_ipv6)`: a VPN with IPv6 disabled never
advertises an IPv6 fake range, while proxy mode keeps it unless explicitly disabled.

## A/B follow-up

1. Ship with the switch off. Enrol a small cohort through the settings bridge
   (`settings.set` with `dnsFakeipScoped`) and compare DNS leak results, resolution
   failures and connection success against the control group.
2. If scoping wins, flip the registered default in `SettingsRegistry.kt` and
   `settings_defaults.go` together, regenerate `settings_schema.go`, refresh the
   config-golden expectations, then remove the legacy branch and the
   `ANDROID_OMITTED` audit entry. If it loses, delete the flag and the scoped branch.
3. Keep the audit whitelist entry while the flag is hidden from the UI; it is an
   explicit A/B decision, not a permanent UI omission.

Regression test: `config_build_dns_fakeip_scoped_test.go` covers both render modes
(legacy global rule vs. direct-first/proxy-fake/final-fallback) and all four IPv6
range combinations.
