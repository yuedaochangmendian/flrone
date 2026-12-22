# Bundled route-profile templates

Each `*.json` here is copied into `app/src/main/assets/routeprofiles/profile/`
by the routeprofiles build step. A template is an object:

```json
{ "name": "Shown in New from preset", "rules": [ /* native route rules */ ] }
```

Every `rule_set` tag must exist in the pinned
[appshubcc/bett-rules](https://github.com/appshubcc/bett-rules) catalog
(`srslist.h`); `tools/local-build/check_routeprofiles.py` enforces that.

## `Split_CN_Direct.json` — Split CN Direct

The minimal domestic/foreign split analysed from AIsouler/MyClash's
`Script/Script.js` (`极简国内外分流模式`):

- QUIC on UDP/443 is dropped up front;
- private destinations and private domains go `direct`;
- `geosite-cn`/`geosite-geolocation-cn` plus the CN branches of Apple, Microsoft,
  Nvidia, Synology and Steam go `direct`;
- `geoip-cn` destinations go `direct`;
- `geosite-geolocation-!cn` and the AI set go `proxy`; everything else falls to
  the profile's `final` outbound (proxy by default).

Deliberate differences from the source script: its per-service groups, region
groups and DNS block are not carried over; `games_cn`/`games_download_cn` have
no equivalent tag in the pinned catalog; `clash_mode` rules are omitted because
the app's outbound-mode switch owns that decision.

## `Yixuan_ReF1nd.json` — Yixuan reF1nd

The routing half of YiXuanZX/rules' `sing-box_reF1nd.json`, mapped onto
Flrone's route shape and bett-rules tags:

- DNS is hijacked; YouTube UDP/443 (QUIC) is rejected with `drop`;
- the three ad/telemetry hosts `abyss.cyapi.cn`, `ad.cyapi.cn` and
  `gather.colorfulclouds.net` are rejected;
- AI (`geosite-category-ai-!cn`), Telegram (`geosite-telegram` +
  `geoip-telegram`) and the foreign sets (`geosite-github`, `twitter`,
  `youtube`, `google`, `gfw`) go `proxy`;
- private IPs/domains and Chinese domains/IPs go `direct`; everything else
  falls to the profile's `final` outbound (proxy by default).

Deliberate differences from the sing-box template: its `ai`/`tg` selector
groups collapse to Flrone's `proxy` outbound (the app has one proxy chain per
route table); `clash_mode` rules are omitted (the outbound-mode switch owns
them); the custom `cn-additional-list-clash.srs` set is approximated by
`geosite-cn`/`geosite-geolocation-cn`; and the `resolve` / `resolve(match_only)`
rules are omitted because the pinned kernel treats a failed lookup as fatal
(Flrone's default route makes the same omission). The DNS half of the template
lives in the DNS page's structured DNS preset (`dnsPresets`), not in this
routing document.

The four upstream Throne `routeprofiles` templates (`Bypass_China`,
`Bypass_Iran`, `Bypass_Russia`, `Proxy_China_Blocked`) remain intentionally
unbundled.
