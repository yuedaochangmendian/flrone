# Bundled route-profile templates

These four JSON templates are copied into `app/src/main/assets/routeprofiles/profile/`
by the routeprofiles build step. They are derived from
[throneproj/routeprofiles](https://github.com/throneproj/routeprofiles) (GPL-3.0)
and only reference rule-set tags published by
[appshubcc/bett-rules](https://github.com/appshubcc/bett-rules) at the commit
pinned in `.github/actions/routeprofiles/action.yml`.

- `Bypass_China.json`, `Proxy_China_Blocked.json`: unchanged upstream tags.
- `Bypass_Iran.json`: `geosite-ir` was replaced by bett-rules'
  `geosite-category-ir` (bett-rules does not publish a bare `ir` geosite).
- `Bypass_Russia.json`: `geosite-ru` / `geosite-ru-available-only-inside` were
  replaced by `geosite-category-ru`; `geoip-ru` is unchanged.

Profiles that only worked through external direct URLs (`Proxy_Antizapret`,
`Proxy_Refilter`), a rule source bett-rules does not publish
(`Proxy_Russia_Blocked`), or remote throneproj profile bundles (`Profile_*`)
are intentionally not bundled.
