# dns_fakeip_scoped — scoped FakeIP A/B

Bridge key `dnsFakeipScoped`, settings row `dns_fakeip_scoped`: boolean, **default `true`** (scoped mode B). The legacy branch stays reachable by setting it to `false` for rollback.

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

Scoped mode won the device comparison (direct sites resolve via direct DNS, proxy
sites via FakeIP, remaining traffic via `dns_final_out`), so the registered default
is now `true` in `SettingsRegistry.kt` and `settings_defaults.go`. The frozen
config-golden fixtures pin `dns_fakeip_scoped=false` explicitly so they keep testing
the legacy render; scoped rendering is covered by
`config_build_dns_fakeip_scoped_test.go`. Keep the flag and the legacy branch for one
release as a rollback switch, then remove them together with the audit whitelist
entry.

Regression test: `config_build_dns_fakeip_scoped_test.go` covers both render modes
(legacy global rule vs. direct-first/proxy-fake/final-fallback) and all four IPv6
range combinations.
