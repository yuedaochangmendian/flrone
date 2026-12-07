# Bundled route-profile templates

`Split_CN_Direct.json` is copied into
`app/src/main/assets/routeprofiles/profile/` by the routeprofiles build step.

Policy: the minimal domestic/foreign split analysed from AIsouler/MyClash's
`Script/Script.js` (`极简国内外分流模式`), mapped onto Flrone's rule shape and the
rule-set tags published by [appshubcc/bett-rules](https://github.com/appshubcc/bett-rules)
at the commit pinned in `.github/actions/routeprofiles/action.yml`:

- QUIC on UDP/443 is dropped up front: many exits stall HTTP/3 while TCP works, which made latency tests and Play downloads hang;
- private destinations and private domains go `direct`;
- `geosite-cn`/`geosite-geolocation-cn` plus the CN branches of Apple, Microsoft,
  Nvidia, Synology and Steam go `direct`;
- `geoip-cn` destinations go `direct` (after `resolve`, so FakeDNS destinations
  have a real address);
- `geosite-geolocation-!cn` and the AI set go `proxy`; everything else falls to
  the profile's `final` outbound (proxy by default).

Deliberate differences from the source script: its per-service groups (Google,
Telegram, Steam, AdBlock, region groups) are not carried over — the minimal mode
disables them too; `games_cn`/`games_download_cn` have no equivalent tag in the
pinned bett-rules set (the nearest is `geosite-gamesplanet`, which is not CN-only);
and its DNS/hosts block is configuration, not routing, so it stays in the app's
DNS settings. `clash_mode` rules are omitted because the app's outbound-mode switch
owns that decision.

The four upstream Throne `routeprofiles` templates (`Bypass_China`,
`Bypass_Iran`, `Bypass_Russia`, `Proxy_China_Blocked`) are intentionally not
bundled; Flrone ships this one authored template.