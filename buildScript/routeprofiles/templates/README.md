# Bundled route-profile templates

`Split_CN_Direct.json` is copied into
`app/src/main/assets/routeprofiles/profile/` by the routeprofiles build step.
It is written for Flrone from public routing ideas (the referenced
`YiXuanZX/rules` template declares no license, so no text was copied) and only
references rule-set tags published by
[appshubcc/bett-rules](https://github.com/appshubcc/bett-rules) at the commit
pinned in `.github/actions/routeprofiles/action.yml`.

It routes private and CN traffic direct, proxies the AI/Telegram/foreign sets,
rejects ads and YouTube QUIC, and leaves the exit choice to the profile's
`final` outbound. An explicit `resolve` action follows the private/reject rules
and precedes the proxy/CN rules: FakeDNS destinations need real addresses before
the router selects an outbound. The source template's two `clash_mode` rules are
omitted: Flrone's rule store has no clash-mode field, and the app's
outbound-mode switch owns that decision.

The four upstream Throne `routeprofiles` templates (`Bypass_China`,
`Bypass_Iran`, `Bypass_Russia`, `Proxy_China_Blocked`) are intentionally not
bundled any more; Flrone ships one authored template instead.
