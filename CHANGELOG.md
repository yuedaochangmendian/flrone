#### 4.20.0

This line hardens the surfaces the kernel switch exposed: a fresh install can import
a single node again, the config builder stops emitting what the pinned kernel
rejects, and CI stops reporting green on checks it never ran.

**Changes**

* **Bundled route and DNS presets from the Yixuan `reF1nd` template.** The routing
  presets now ship `Yixuan reF1nd` (YouTube QUIC reject, ad-host reject, AI /
  Telegram / foreign sets to `proxy`, private and CN destinations direct) next to
  `Split CN Direct`; both are `{name, rules}` objects so the preset picker reads
  them. The DNS page gains a matching structured DNS preset (Google DoH proxy,
  AliDNS DoH direct, FakeDNS with IPv6 disabled, hosts bootstrap, final direct,
  4096-entry persisted cache, 2s timeout), and the DNS server suggestion lists
  include those endpoints. `clash_mode` and fatal `resolve` rules stay out, as in
  the default route.
* **A fresh install no longer fails the single-node import.** `profiles.json` does
  not exist until the first write, and the create paths read it strictly, so the
  very import that would seed it answered "profiles.json is missing (migration has
  not run)". Genuine absence is now tolerated on the create paths — the current
  group lookup, the profile resolution `config.prepare` does, and the member lookup
  the first insert needs — while a corrupt document still throws. `GroupRepo`'s
  pure reads stay strict: they never fall back to the retired Room rows.
* **A single imported node lands where the user can see it.** The node goes into
  the single-node container, which the profile grid never lists, and four import
  paths ended on a screen that does not show it: a pasted single node, a pasted
  batch, the add page's file/clipboard/QR imports, and a platform import intent
  (a share link or a file the system hands the app). All four now switch to the
  node page.
* **The config builder no longer emits what the pinned kernel rejects.** Its decode
  is strict, so one unknown key refuses the whole config. Fixed: TLS `fragment` and
  `record_fragment` are mutually exclusive in the kernel and were both emitted;
  the same for a route action's `tls_fragment` / `tls_record_fragment`; xhttp no
  longer carries the removed `congestion_controller` / `cwnd` and gained the
  kernel's `quic_congestion` / `quic_up` / `server_max_header_bytes` / `user_agent`
  / `download_settings`; an empty NTP `interval` is left out instead of failing
  duration parsing; and a rule's editor `name` — which the route page keeps as its
  label — is dropped before it reaches the kernel, which has no such field.
* **mKCP is no longer offered.** The pinned kernel has no such transport, so a
  profile that used it could never start. The build now says so by name instead of
  producing a config the kernel refuses, and the editor no longer offers it; an
  existing profile keeps showing its fields so the transport can be switched away.
* **TLS `spoof` / `spoof_method` take effect.** Both were parsed and then never
  written, so a profile carrying them — the juicity importer stores both — silently
  ran without its TLS spoof.
* **The status card is built from a shared skeleton.** `DashboardCard`,
  `DashboardCardHeader`, `DashboardCappedRow`, `DashboardFitText`,
  `DashboardDensity` and `StatusCardMetrics` replace the card's own header row,
  shadow list and scattered literals.
* **CI builds the kernel that previews ship.** No workflow set `THRONE_FLAVOR`, so
  CI only ever built full while previews carry lite; lite is now built and verified
  alongside it. The schema gate compared the raw `cmd/schemagen` output against the
  committed post-processed asset — a pair that can never match — and is replaced by
  the invariant the editor depends on. The golden config harness no longer skips
  kernel validation silently: run without the build tags, 30 of 37 fixtures were
  never checked, and that gap is now reported.
* **Four runtime fixes.** A failed interface-monitor start released neither its
  handle nor its map entry; `stopTun` could delete the tun's JNI global ref while a
  dial goroutine was still calling `protect` through it; a `core.nativeClose`
  queued by a destroyed engine could close the core a new engine had adopted; and
  five `restore` / `set` methods treated a missing key as "clear it" and answered
  success, which for `settings.documents.restore` deleted both live documents.
* **The Proxies and Profiles grids pull down to refresh, FlClash-style.** Pulling
  the proxies grid down on a phone delay-tests the current group (bolt glyph,
  haptic arm); pulling the Profiles grid down updates every subscription, and
  the desktop Profiles bar carries the same sync action. Picker mode opts out
  of the refresh and bounce.
* **The default domain resolver is the remote DNS server.** The default route
  and preset-seeded routing tables name `dns-remote` instead of `dns-direct`,
  and a route document that names no resolver falls back to it with the
  outbound-domain strategy from the settings.
* **Access control drops select-all and clears its footer.** The per-app proxy
  screen's select-all button is gone; the app list now leaves room above the
  floating footer for its last row; and an overflow menu opened from a lifted
  bar item anchors at the bar's end instead of the top-left corner.
* **The status card shows the exit city alone** in its location cell; the
  country stays on the round flag badge.
* **Network handoffs keep the VPN's underlying network current.** The default
  network listener stored the new network for the kernel but never updated the
  running `VpnService`, which still named the lost network from tunnel-build
  time — so ConnectivityService dropped the VPN's INTERNET capability and some
  apps stayed on "waiting for network connection" after a switch. Every
  callback now syncs the VPN's underlying networks (`null` on loss so it follows
  the system default, the new network on arrival).
* **One page per file.** The four remaining multi-page libraries
  (`appearance.dart`, `configurations.dart`, `settings.dart`,
  `settings_pages.dart`) are split into their `*_page.dart` files plus shared
  non-page form/action helpers; `naming_audit.py` now reports zero page-file
  anomalies.
* **Bridge and settings plumbing split by domain.** The 2.4k-line
  `FlronePlatformBridge` delegates its settings, backup/document and
  platform/live handlers to `FlroneBridge*Handlers.kt`; the Go settings defaults
  table is generated from `SettingsRegistry.kt` by `tools/gen_settings_defaults.py`
  (shared rows only, Android-only rows stay hand-written); and CI now gates
  vendored Prism drift with `prism_diff.py --strict`.

**Upgrading from v4.19.0 or earlier**

* **A v1 route document no longer blocks the config build.** The route document
  became a version-2 library of routing tables on 2026-12-08, after v4.19.0
  shipped, and the reader refused every file whose version was not 2 — so an
  upgrade failed the whole build and no tunnel could start. A v1 document is now
  read as a one-profile library (id 1, named Default) and rewritten as v2 at
  startup; the revision is preserved and a newer-than-this-build version is still
  refused.

**Routing**

* **A backup carries every routing table again.** The Dart route-document layer
  still read the retired v1 shape, so every export dropped the user's routing
  tables while the container still claimed to carry them and a restore skipped
  them silently. Export now carries the whole v2 library, the container claims
  routes only when a row is really present, the attached restore replaces the
  whole library (the kernel accepts `{"profiles": [...]}` alongside the legacy
  `{"route": ...}`), and the profile card's rule count reads the active table.
* **The default route no longer rejects a connection when DNS fails.** Its bare
  `{"action":"resolve"}` rule is gone: the pinned kernel makes a failed lookup
  fatal and has no tolerant resolve (`match_only` only redirects a success), and
  naming a `server` would still be fatal and would break under `use_dns_object`,
  where none of the builder's DNS tags exist. `geoip-cn` still matches IP
  destinations; a domain only `geoip-cn` would have caught now falls to
  `final: proxy`. The bundled `Split_CN_Direct` preset lost the same rule.
* **The default route's QUIC reject is a QUIC reject.** It rejected every UDP/443
  packet, including HTTP/3 to private and China destinations the following rules
  send direct; it now carries `protocol: quic`.
* **The default route's dead AI rule is gone**, with the rule-set only it
  referenced — it routed AI domains to `proxy`, which `final` already is.
* **A named rule no longer breaks every build** — the editor's `name` label
  reached the kernel, which has no such field.
* **The mirror and the outbound-domain strategy reach the default route.** The
  `rulesetMirror` setting only rewrote the adblock and prerequisite URLs, so the
  default route fetched straight from `raw.githubusercontent.com`; every remote
  provider goes through the mirror now. The default resolver dropped the
  strategy the setting supplies, so "Outbound domain strategy" had no effect on
  it; the build fills the gap and a document that spells a strategy out still
  wins. `rulesetMirror` also defaults to 0 (GitHub itself), which is what its own
  comment says — the previous default was the mirror that comment warns times out
  — and the picker's labels now match the mirrors the builder actually uses.
* **Selecting a rule's IP version no longer fails the save.** The editor stored
  `ip_version` as the string "4"/"6" and the kernel declares an int.

**Host bridge**

* **Ten more channel methods fail loudly on a malformed payload** instead of
  treating a missing key as a real value: `markers.restore` (`rows: null` wiped
  every marker), `backup.container writeBytes` (a missing `bytes` truncated the
  container to zero bytes), `settings.set` (a missing `value` silently flipped
  security switches), `dashboard.lan.set`, `systemProxy.set`, `wifi.watch`,
  `subscription.foreground`, `driver.ready` and the four `*.visible` feeds.
* **A timed-out document write no longer looks like a success.** `addProfiles` /
  `addGroups` caught the 60 s timeout as a plain cancellation and returned
  normally, so the caller went on with a temporary negative id while the write
  could still land; a retry duplicated it.
* **A failed start can no longer tear down the next one.** `start()` did not
  advance the generation counter on its own failure, so the retry reserved the
  same number a stale tun token still carried.
* **An old engine can no longer drop a new engine's FFI claim** — the drop is
  identity-guarded now, like the hooks beside it.
* **The kernel no longer deletes another writer's temp file.** Its startup
  cleanup accepted anything ending in `.tmp` and containing `.json.`, which also
  matched Kotlin's `settings.json.<nano>-0.tmp` and Dart's
  `profiles.json.<micros>.tmp`; it now only removes its own
  `route_object.json.*.tmp`.
* **A network handoff now resets on the arrival, not on the loss.** Android
  reports a Wi-Fi ↔ cellular switch as two callbacks: the old network is lost,
  then the new one arrives. The reset rule answered both, so the loss spent the
  timing guard's one answer on a moment with no network to rebuild on, and the
  arrival that followed was refused as already answered — the handoff ended with
  no reset at all and the old connections stayed up. A loss is now remembered
  rather than answered, and the arrival after it is the transition.
* **A wake reset can no longer overtake its own wake.** The screen-on receiver
  sent the doze hint and the connection reset as two dispatches, each on a
  thread of its own, so nothing said which reached the core first. Every group
  outbound's `InterfaceUpdated` returns early while the core is device-paused,
  so a reset that arrived first closed the connections and refreshed nothing —
  the tunnel came back with the stale interface and resolver state the reset
  existed to clear. They cross as one ordered unit now, hint first.
* **Both reset paths log their decision.** Neither wrote a line, so a reset that
  went missing could not be told from one that never fired. A refused network
  change now logs the stamps the guard read.

**Settings and UI**

* **"Restore defaults" covers every row it shows.** The TUN page omitted its two
  TUN address rows, Core omitted the log level, and Presets omitted the three
  TLS spoof rows while still carrying the key of a row the kernel no longer has.
  A test now pins the row↔key parity for all nine lists.
* **Switching configuration no longer lands on the wrong node.** The member to
  prefer was read from the currently selected group rather than the one being
  switched to, so the fallback silently picked the group's first member.
* **Capabilities refresh after a reconnect** — the manifest object was compared by
  identity, so a changed capability never rebuilt the navigation.
* **The status card gains FlClash's bloom style.** `GlowBackdrop` and
  `BloomStartToggle` join the classic cookie backdrop and `StartToggle`, and
  `bloom` is the default, matching upstream. Appearance and motion only: no new
  preference, no settings entry, no behaviour change.
* **A page's bar buttons no longer outlive it.** A card route lifts a page's app
  bar items into the root overlay so they hold still while the page moves. The
  2026-12-20 Prism sync dropped the paint-time gate that kept a lifted copy
  from painting after its page stopped being current, and the reported symptom
  came back with it: the previous page's buttons sitting on every tools page.
  `bar_item_presence.dart` gates the copy at paint time again (an inactive tab
  or a route that is no longer current paints nothing, and a copy whose source
  box cannot be located paints nothing rather than at its last placement);
  `PrismApp` installs the route observer that repaints a gate a dialog changed
  without moving the route; and a popup opened from a lifted item resolves no
  anchor, since that copy is laid out at the overlay's origin. This is the one
  kit file the sync's patch table wrongly recorded as taken over by upstream.
* **The status card's country badge is FlClash's round flag.** The four-leaf
  badge with a Twemoji flag inside, spinning while a lookup ran, is now a round
  `circle_flags` SVG; a change of exit country turns it like a globe through
  `shaders/flag_globe.frag` instead of swapping the image. Retry, the pending
  skeleton and the unknown-country placeholder are unchanged, and a country the
  host names in full still shows its text, as no flag stands for it.

**Documentation**

* Seventeen statements that the code contradicted were corrected: the default
  rule list and document name, the version and test counts, the CI/local JDK
  pins, the ADR index, the ownership list (`host_facts.json`, `boot_guard.json`,
  and the declared Dart fallback writer for `route_object.json`), the atomic-write
  protocol's document/lock names and lock coverage, mKCP in the README credits and
  the device checklist, and the routing spec.

**Known gap**

* The Dart writer flushes `profiles.json`'s bytes but cannot fsync the directory
  after the rename: `dart:io`'s `Directory` exposes no handle to fsync. A power cut
  in that window can leave the previous name or a zero-length file. Closing it
  needs a platform channel.

#### 4.19.0

This line reworks the node editor and consolidates the release lineup.

**Kernel is the published MiChongs sing-box (preview 65)**

* **The kernel is `MiChongs/sing-box v1.15.0-beta.3-xiaobaf14g.1`, used as
  published.** It replaces the retired `yuedaochangmendian/sbextend` fork, which
  no longer exists; nothing is patched into the kernel. Its base is SagerNet
  1.15.0-beta.3 with MiChongs REALITY / XHTTP / VLESS-encryption.
* **The auto-selector is removed.** The kernel has no `auto-selector` outbound,
  so the feature is gone from the app: the editor, the runtime status and pin
  actions, the config builder's planner and the Go action handlers. A stored
  profile of that type now fails the build with the generic "type is not
  supported" error; other profiles are untouched.
* **`setScreenOff` is removed with it.** It only told the kernel's auto-selector
  to probe less often while the app was backgrounded, and the kernel has no such
  hook. Device doze (`setDoze`) is unchanged.
* **The JSON editor's schema is regenerated from the new kernel.** It no longer
  offers `auto-selector`; `ccm`/`ocm` services are gone with the kernel's own
  removal, and the IKEv2/SSTP endpoints appear only in the editor's schema (the
  app's kernel is built without those tags and rejects them at start).
* **VPN sign-in runs on the kernel's unified VPN interface.** OpenVPN and
  OpenConnect challenges come from `adapter.VPNEndpoint`; the app's dialogs are
  unchanged.
* **No module source ships any more.** Every module the kernel's `go.mod`
  replaces is a published Go module, so the vendored `utls` and `localmods` trees
  are deleted (about 21 MB).

**UI sync with FlClash v0.9.7-pre.2 (preview 65)**

* **Prism UI replaced wholesale by `821e7a1eda`**, the commit FlClash v0.9.7-pre.2
  pins (25 commits past `753da5f8`), and no local patch is kept: every kit file is
  upstream's bytes. A page lays its sections with Prism's `SectionsView`, so the
  first card lands at one height under the bar whether the page opens on a caption
  or not; a form's error is FlClash's banner block above the rows.
* **The bar and the banner on Prism's terms.** The first two bar buttons share one
  capsule group, a form's confirmation among them (it stood alone here). A notice
  banner takes the presses beneath it while it shows (it let them through) and is
  no longer announced. A toggle's switch is a semantics node of its own, named by
  nothing (it was merged with the row's title).
* **Accent ink follows upstream's tone threshold** instead of the contrast this
  tree measured: with the default orange in the vivid or tinted style the ink on
  filled primary surfaces reads 3.6:1 in light mode and 3.3:1 in dark.
* **Dependencies.** `super_sliver_list` and `freezed_annotation` are gone (the logs
  list is Prism's `PrismListView`; Freezed left upstream's models); the shapes come
  from the kit's own copy, and `material_new_shapes` stays a dev dependency for the
  parity oracle only.

**UI sync with FlClash v0.9.6 (preview 53)**

* **Prism UI synced to `753da5f8`.** The segmented control is iOS 27's spring
  thumb with press-drag and a sized variant; the scheme gains solid status
  fills; page transitions, drag-back and sheets cost less while a page moves
  under them; the scaffold, glass capture and text got a paint/layout pass.
* **Dashboard.** A second status card, Session, shows the running session's
  elapsed time and outbound mode. The exit IP's quality now carries FlClash's
  purity score (0-100, with Good/Normal/Risky bands) beside the band label and
  in the details.
* **New default accent.** FlClash's orange-red `#F04D13` replaces the blue seed
  for new installs and the reset action; it leads the accent palette.
* **Routing.** The route editor no longer lists rule-set providers (they are
  picked per rule and come from the profile catalog), and the rule-set/sniffer
  picker is a sheet that springs over the rule form instead of a full page.

**Fixes and background keep-alive (preview 52)**

* **Background survival, ported from Bettbox.** The notification page gains
  **High-priority notification**: the service notification moves onto silent
  `IMPORTANCE_HIGH` channels (`service-vpn-high` / `service-proxy-high`) and a
  flip under a running service re-promotes it live. The service notification is
  now ongoing and is re-asserted on screen-on/unlock (some vendor ROMs freeze a
  dozed service until another `startForeground`). The VPN service declares
  `SUPPORTS_ALWAYS_ON`, so the system can offer Flrone in Settings > VPN.
* **Background restrictions row works.** It opened the mainland-app classifier
  instead of a settings screen; it now opens the vendor autostart page
  (MIUI/HyperOS, EMUI/HarmonyOS, ColorOS, OriginOS, Flyme, ZUI) and falls back
  to the app details page. The battery row also shows Android's "Restricted"
  state instead of claiming background operation is allowed.
* **Three fake entry points removed.** The configuration editor's Template
  action is disabled unless the document is empty (it used to be a silent
  no-op); Validate now shows its success banner (the host answers nothing on
  success, so the old null check made it unreachable); About's "Rate the app"
  is gone because the app has no Play listing (verified 404).
* **LAN listener form honours its revision.** `dashboard.lan.set` carried a
  revision the host ignored, so a stale form overwrote a newer change; the
  host now refuses a mismatched revision. The caption no longer claims a
  per-profile listener — the mixed inbound is shared by every configuration.
* **Dead no-ops deleted.** The `subscription.schedule` compatibility arm is
  gone (the URL-edit refresh enqueue is Dart's subscription runtime), and the
  empty `clear_dns_cache` platform hook is documented as intentional.
* **Reset settings reads as its neighbours.** The row under Other wears the
  same icon colour, press feedback and chevron as Logs and About.

**Changes**

* **Node editor, reference layout.** Every parameter is now a row with a leading
  icon, the parameter name, and the current value stacked underneath; tapping a row
  edits it (a text/number/password dialog, the choice sheet, or a boolean toggle)
  instead of the old right-aligned inline inputs. Server and port are separate rows
  again, Multiplex has its own collapsible group, and the first group is titled
  "Protocol".
* **arm64-v8a releases, full and lite.** Releases default to the 64-bit ARM build;
  each stable release ships a full and a lite edition (lite drops WireGuard,
  OpenVPN, OpenConnect and naive). The IP card now shows the first reachable answer.
* **Kernel: MiChongs `michongs.9`.** The shipped kernel is the writable fork
  [yuedaochangmendian/sbextend](https://github.com/yuedaochangmendian/sbextend)
  `v1.15.0-alpha.16-michongs.9`, a throneproj `75157d58` alpha.16 base with REALITY,
  XHTTP, VLESS-encryption, juicity and v2raykcp. The uTLS fork now ships **in-tree**
  (`third_party/utls` in the kernel, mirrored to `buildScript/core-patch/utls`), so
  kernel builds no longer fetch the utls mirror. The pin lives in
  `buildScript/apply-core-patch.sh`.
* **Latency tests and Play downloads.** The default route drops QUIC on UDP/443
  (`Block QUIC`, seeded and editable), because exits that stall HTTP/3 made latency
  tests fail and Play downloads sit at "waiting". Latency probes retry once, keep a
  working verdict on failure, use an 8 s floor and surface the probed URL.
* **DNS without the raw object.** The DNS object is retired and migrated away; the
  structured DNS page is authoritative and now exposes **Optimistic DNS** and its
  timeout. Scoped FakeIP is the default: direct sites use the direct resolver, proxy
  sites use FakeIP, the rest follows the DNS final.
* **Settings apply themselves.** Settings changes reload the service without a
  dashboard "Apply/restart" prompt; process-level keys take effect on the next launch.
* **Robust config import.** A whole sing-box config file imports by its `outbounds` (dns/route/inbounds ignored); unknown fields and unknown outbound types are preserved instead of dropping the file; SIP008 `id`/`remarks` and `{nodes:[...]}` / clash `proxies` shapes are recognized; the editor schema accepts fields the kernel knows but the schema does not model.
#### 4.18.0

This line adds profile merging, closes the in-app update loop, and turns the
diagnostics that used to need adb into a one-tap export.

**Changes**

**Release 4.18.0**

* **Two editions.** 4.18.0 is the first stable release of this line and ships
  two signed builds from the same app: **full** (every protocol family) and
  **lite**, whose kernel is built without WireGuard, OpenVPN, OpenConnect and
  naive — those outbound types are hidden in the UI — cutting the arm64 APK
  from 38.6 to 31.5 MiB. Both are arm64-v8a.
* **The IP card shows the first reachable answer.** The egress probe now races
  every source and paints whichever valid answer returns first (with an added
  HTTPS fallback) and gives a slow but reachable node more time, instead of
  reporting it unreachable when a source misses a short window.

**Fixes (preview 22)**

* **The IP card shows the first reachable answer.** The egress probe now races
  every source and shows whichever valid answer comes back first, instead of
  waiting out a 700 ms window for the preferred one; an added HTTPS source
  (`https://api.ip.sb/geoip`) keeps a blocked cleartext/ip-api host from
  reporting "unreachable" when another route works. Location and quality
  details still fill in afterwards.

**Hardening (preview 18)**

* **Streaming backup and restore.** WebDAV and local SAF/share imports stream
  the THRN container through a capped private file instead of holding base64
  copies; restore takes a `thrPath` and releases the staged file on success or
  failure, cutting the peak from hundreds of MiB to a few MiB.
* **Route document lock.** The kernel now takes the same
  `documents/global_route_rules.json.lock` as Dart around each read-merge-write,
  closing the last-writer window recorded in §5.2.
* **Cleanup and i18n.** Removed the last dead host-call arms and stale
  Kotlin/Go comments, deleted 17 unused resources per locale, translated the
  VPN consent notice into all 19 locales, and enabled `unawaited_futures` for
  the Flutter tests.

**Hardening (preview 17)**

* **Core lifecycle and action bus.** Generation tokens now fence stale core/TUN
  teardown, the JNI crossing runs off the main thread, message-port detach is
  part of the C ABI (35 live exports), and the Go action bus reports bounded
  deadlines, encoded-result fallbacks and panic fences.
* **Profiles and subscriptions.** Multi-selector status no longer reuses the
  primary plan, selection writes are race-free (rename-take lock), and
  subscription refresh has an overall deadline, retry/guard reporting and a
  terminal apply check.
* **Data and backup.** Document writes are atomic (fsync/rename), the restore
  journal heals by phase and refuses to start over an unhealed rollback, and
  backup limits and key filters agree on both ports.
* **Security.** Android and Dart cleartext policy now agree (loopback/private
  literals only), WebDAV has an explicit local-network cleartext opt-in,
  imported remote URLs are rejected before they are saved, and host errors are
  redacted.
* **UI and accessibility.** 48 dp targets, chart semantics, reduce-motion
  coverage, the restored i18n gate, and explicit WebDAV/restore dialogs.
* **Background cost.** Dashboard cadence is adaptive (1 s visible, 5 s hidden;
  2 s/10 s on low-RAM devices), widget and notification updates throttle
  off-screen, and Dart pauses sparkline/notification work while hidden.
* **Cleanup and gates.** Dead code was removed across Kotlin, Dart, Go, C/C++
  and tooling; bindgen now emits the action-bus and FFI shapes byte-for-byte;
  1649 Flutter tests, 827 JVM tests and the three-ABI build pass locally.

* **Merge profiles.** Select two or more profile cards: the kernel combines
  their stored sing-box documents (outbounds, route rules and rule-sets, with
  tag collisions renamed and references rewritten), and the result becomes a
  new profile through Dart's document service. The sources are untouched and
  the dialog lists every warning (renamed tags, sections kept from the first
  profile, conflicting rule-set tags).
* **In-app update install.** A release with an update manifest now downloads
  the current ABI's APK in the app, verifies its SHA-256 while streaming, and
  hands it to the system installer. The host re-checks size, digest, package
  identity, version, signature and signer before the PackageInstaller session;
  a browser fallback stays for releases without the manifest.
* **Update downloads resume.** An interrupted transfer leaves a `.part` file
  and a small sidecar (URL, digest, size, ETag), and the next attempt continues
  with `Range`/`If-Range` when the server still serves the same revision; a
  changed resource, a range mismatch or a 416 restarts cleanly. The resume pair
  survives an app restart for up to a week (older leftovers are cleared), while
  cancels and checksum/size refusals still delete it. A resumed download
  re-hashes the bytes already on disk before streaming the remainder, so the
  final SHA-256 and size gates are unchanged.
* **Kernel moves to sing-box alpha.16.** Throne is pinned to `8cf3333e`
  (1.5.0 dev) and the maintained fork is rebased as `v1.15.0-ext.12` on its
  official `v1.15.0-alpha.16` base. The 135 kernel commits since the old base
  bring OpenConnect/Cloudflared/AnyTLS/ShadowTLS/Snell/VMess fixes, the new
  QUIC/H2/H3 packet paths, FakeIP persistence and Android auto-redirect/TUN/DNS
  fixes; XHTTP, mKCP, VLESS Encryption and Juicity are kept. The bridge overlay
  needed two small adaptations (the upstream probe timeout helper and the scan
  request's `TraceColo` field); the regenerated schema carries the new options.
* **B-box-era identifiers are gone.** The UI preference document is now
  `flrone_ui` (a one-time copy migrates `bbox_ui`, then removes it), the
  outbound-mode setting is `flrone_outbound_mode` (existing
  `bbox_outbound_mode` rows are renamed on read and on every settings write,
  including backup restore), and the leftover thread/temp-file/log prefixes,
  test data and stale Bbox class files were renamed or removed. No user data
  or settings are lost by the rename.
* **The IP card answers sooner.** The egress probe now starts during the
  450 ms start morph instead of waiting for it to finish (the flag spin stays
  paused), the ip-api request asks only for the fields the card parses, and a
  route change cancels the in-flight probe so the next route does not queue
  behind it.
* **Per-app and TUN settings apply immediately.** Saving the access-control
  list or a TUN-shape value (MTU, CIDRs, routes, IPv6, allow-bypass, system
  HTTP proxy, metered) now re-establishes the Android tunnel in place instead
  of asking for a full Flrone restart. A plain core reload reused the old
  descriptor, so the allow/deny list and link properties stayed stale.
* **Doze wake resets the network.** Waking from device doze now runs the core's
  network reset after un-pausing, so a default-network or DNS change that
  happened while the screen was off no longer strands existing connections
  until the app is restarted. Repeated doze broadcasts stay edge-triggered.
* **Diagnostics bundle.** The Logs page can export one structured text file
  with app/core/device facts, the memory metrics, the newest crash record, an
  allow-listed settings summary and the redacted log tail. Credentials and
  subscription URLs never enter it; the native log redactor runs over the
  final file too.
* **Idle memory trim.** Going to background asks the kernel for one light GC
  plus a native allocator purge when no instance is running or the tunnel is
  not moving traffic; a busy tunnel is left alone. The kernel reports heap
  metrics alongside the decision.
* **Import hardening.** Externally opened profile/backup files are limited to
  content/file schemes and read through a bounded stream (16 MiB for documents,
  64 MiB for backups), so a mislabeled huge file is refused before it is
  buffered.
* **Smaller rebuilds.** The Connections card watches a derived count record
  instead of the whole feed, the dashboard reacts only to card layout changes
  instead of every preference write, and the Clash API secret repair moved off
  the main thread at startup.
* **Widgets and notification.** A package update redraws the widgets instead of
  leaving a stale "Connected"; identical speed text skips the binder call.
* **Exit lookup provider.** The provider selected for exit lookups now also
  drives IP test batches, not just the egress card.
* **Signing.** Release builds are signed with APK Signature Scheme v3 in
  addition to v2, ready for a future signing-key rotation.
* **Exit card follows Bettbox.** The home IP card probes ip-api first with
  language-aware country/region/city names and keeps freeipapi as the location
  fallback (the wider race and route-keyed cache stay). ipwho/geojs/ip.sb are
  organization-heavy for non-native or anycast addresses, so they are selectable
  through the lookup-provider setting instead of automatic fallbacks; even then
  their country/region/city are overlaid with ip-api's edge location (the
  provider keeps supplying ISP/ASN), so the flag follows the exit rather
  than the ASN holder's registered country. TW/HK/MO
  are derived from a CN code or region text, and the card shows one
  `country · city` line. A repeated probe that returns the same address keeps
  its quality; automatic events no longer regrade it — only a manual refresh
  forces a new IP and quality check. Flags use the bundled Twemoji font, so a
  ROM whose system font has no flag glyphs no longer draws two boxed letters
  (the font's Apache-2.0 / CC-BY-4.0 notice is registered in the license page).
* **Bundled startup defaults.** A fresh install starts from the bundled split:
  the six converted rules (DNS, private IPs, private domains, the FakeDNS
  resolve action, AI, China) are the default global rule table (the editor
  shows them; deleting every rule leaves the table empty instead of re-seeding),
  and FakeDNS, the DNS/TUN/port defaults follow the template — the DNS object is on
  by default with separate `dns-direct`/`dns-remote`/`udp-dns`/`fakeip` servers,
  CN queries go to the UDP AliDNS server, Google DoH is the remote server,
  final is direct, the cache is 4096 entries with a 2s timeout and persistence,
  predefined ali/google hosts, TUN `172.19.0.1/30` + `fdfe:dcba:9876::1/126`
  with IPv6 on, mixed inbound 7890, and the API dashboard on 9090. Existing
  settings and an existing rule document always win over the defaults.
* **One rule-set source.** The geosite/geoip catalog is now the
  [bett-rules](https://github.com/appshubcc/bett-rules) set only: 2,290 entries
  generated from a pinned commit through a blob-less partial clone. The 42
  compatibility tags, direct-URL profiles and remote profile bundles are gone;
  one Flrone-authored bundled template references only bett-rules tags (the
  upstream Throne `routeprofiles` templates are no longer bundled), and adblock
  uses the bett-rules category-ads-all set. On upgrade, `seedIfChanged`
  replaces a previous release's `filesDir` catalog.
* **Local site icons.** Traffic statistics now fetches each domain's own
  touch icon / favicon, decodes it with the Flutter engine (including the PNG
  payload inside an ICO), squares it to 32–96 px and caches it under
  `filesDir/site_icons`. Google's favicon endpoint is no longer used; misses are
  remembered for a week, and a site's icon is never fetched from a private,
  loopback or reserved address.
* **Proxy display settings.** The Style switch (Tabs/List) is removed: the
  proxies page always uses the card-grid tabs appearance. Sort, layout and size
  remain the navigation dock's label-only sliders, and the behaviour rows are
  Prism list toggles.
* **Leaner settings.** The advanced tuning rows that only need their defaults
  are gone from the settings screens: the DNS cache section, underlying/reverse
  DNS, TUN addresses, NTP port/interval/outbound, Mux Brutal, HTTP/2 and QUIC
  tuning, subscription TLS/HTTP versions and custom HWID parameters, and the
  tool test timeouts/concurrency/URLs. Their stored keys and defaults are
  unchanged, so an existing value keeps applying; `useDnsObject` remains the
  DNS escape hatch.
* **UI audit fixes.** App-level dialogs now push on the root navigator instead of
  the banner host's context; Prism remote focus turns on for tablets and
  TV-width windows; controller errors use an error-level banner; dashboard
  layout save failures and route-refresh discards are surfaced; and a timed-out
  bulk update no longer counts unfinished profiles as updated. Text scale stays
  capped at 1.4 by product decision. Later passes made banners and inline form
  errors live regions, restored the 48dp tap target on small icon buttons while
  keeping their 28–32dp visual, stopped bar actions staying hidden after a
  dialog closed, labelled the traffic charts, let the speed-test dialogs fit a
  narrow phone, chose `onPrimary` by measured contrast (4.5:1 for every shipped
  accent), moved ad-hoc corners and mono sizes onto the shape/type scale, and
  narrowed page rebuilds to the fields they draw (Proxies, proxy cards,
  settings, backup, appearance).
* **Preset rules.** The routing page's rule action is now FlClash's
  quick-action sheet. It offers the bundled "Private/CN split" plus the three
  FlClash presets kept for this build (block QUIC, proxy-loopback guard, LAN
  direct) and shows every rule a preset expands to before it is added. Selected
  sets are inserted ahead of the policy rules but keep leading `hijack-dns`
  rules first: a block appended after the China/foreign routes would never
  match. Closing the sheet leaves the routing page's action buttons intact, and
  the old free-text bulk-add dialog is gone.
* **Bettbox mode-switch parity.** The existing "Close connections after
  switching" preference now also applies when the outbound mode changes,
  matching Bettbox v1.20.2.
* **Subscription auto-update now follows Bettbox.** Automatic updates run only
  while the app is in front: a 24 h profiles timer plus a resume catch-up (5 s
  delay, 60 s throttle) refresh the subscriptions whose interval elapsed, with
  the same one-minute grace and a 2 s pause between groups. The WorkManager
  background poll is gone; a failed group retries on the next foreground
  instead of being deferred for a full interval.
* **Single-engine cleanup.** The dead service-engine classes
  (`ServiceEngineManager`, `ServiceBridge`, `service_entry.dart`,
  `KernelProxy`) are deleted; the kernel runs in the UI engine's driver and
  adopts the process-level `NativeCoreOwner` handle. A deferred tile/boot start
  now retries its empty rule-sets natively (15/60/300 s), so a "start without
  waiting" launch is no longer stuck with no rules.

**Verification**: `flutter analyze --fatal-infos` clean, 1522 Flutter tests,
671 JVM tests with JaCoCo line coverage 24.23% (floor 18%), 19 catalog-tool
tests, `assembleOssDebug` passed, Go `mobile` tests (excluding the pre-existing
Windows `TestParseProfileRequest*` path-escaping failures), the profile corpus
and config golden suites, and the action/channel/platform/symbol audits are
green. No device matrix was run.

#### 4.17.5

Config generation now runs entirely in Go: the Kotlin ConfigGenerator path is
gone, and every outbound type Kotlin could build is supported again.

**Changes**

* **One config path.** The service driver calls `config.prepare` (random mixed
  port, dashboard port fallback, secret repair, dashboard unpack, empty
  rule-set, deferred-start consent) and then the Go `configBuild` action.
  Kotlin no longer builds start configs; ConfigGenerator, CoreConfigs,
  BoxInstance and their generator-only models/tests are deleted.
* **All outbound types.** tuic, juicity, trusttunnel, anytls, mieru, snell,
  shadowtls, standalone masque, openvpn(-client), openconnect, ssh and naive
  are ported to Go with byte-identical builds. tailscale and extracore remain
  InvalidOutbound as they were in Kotlin. A coverage test pins the full factory
  matrix.
* **Test configs from Go.** The Kotlin test session, probe and
  subscription-filter DNS lookup use the new `build_test_config` host call;
  an unknown type is skipped with the Kotlin reason instead of failing the
  whole batch.
* **Kotlin outbound model deleted.** The node editor and the group-content
  import now talk only to the Go profile codec
  (`profileNewOutbound`/`profileImport`/`profileNormalize`/`profileValidate`/
  `profileExport`). The 40-file `outbound` model, `FlroneNodeEditorLegacy`,
  `SettingsMapper` and the reflective proguard keep rule are gone; a Go
  refusal is the editor's error instead of a second Kotlin implementation.
  chain, custom and autoselector gained their Go save gate so the typed forms
  keep working.
* **Node editor fixes.** The stored validator now covers vmess, vless, trojan
  and hysteria (TLS/transport values, VLESS encryption and Vision, hysteria
  ports/hop/obfs/realm, shadowsocks 2022 keys and plugin casing) so a vless
  node saves normally. `throne://add/` / `json://#` JSON links are importable
  again, partial imports keep the supported entries of a paste, and the
  `profiles.relay` reply no longer raises `Unsupported value: 'kotlin.Unit'`.
* **Subscription and selector safety.** A partial subscription body keeps the
  old rows of the entries it could not parse instead of deleting their nodes;
  a user edit during a download is detected via a revision ticket before the
  answer is applied. The auto-selector status now comes from the running core
  (phase, counters and ranked members), and deleting a member prunes its
  references from selector `pool`/`last_built`/`pinned_id`.
* **Corpus gate.** The frozen profile corpus now byte-compares export, import,
  validate and migrate payloads, not just blank templates; it caught and fixed
  a shadowsocks share link that dropped its multiplex query.
* **Batch import and live pin.** Pasting many nodes now goes through one
  `nodeCreateBatch` call: the Go codec parses every entry, one batch write
  persists them and one document revision is written, with per-row failures
  still reported. The selector's pin/recheck goes to the kernel's
  `AutoSelectorAction` (`autoSelectorAction`), and the core's `pool-<i>` member
  tags map back to profile ids, so pinning works on the live selector instead
  of only in the shadow state.
* **Build.** Content stamps cover schema/routeprofiles/dashboard as well as the
  kernel/AAR and skip every unchanged step. The kernel is staged into
  `core/build/generated/throneJniLibs` instead of the source tree, three ABIs
  build in parallel (`CORE_JOBS`), and the unused x86 CMake ABI is skipped. The
  release keystore is written by a `WriteReleaseKeystore` task instead of at
  configuration time, so signed builds reuse the configuration cache too. CI
  publishes the AAR + c-shared once per run and later jobs reuse them after
  checking the inputs key and the kernel symbols; a nightly full run catches
  toolchain drift and the actions are pinned by SHA.
* **Golden coverage.** 56 started-config fixtures and 5 buildTest envelopes
  are frozen after the Kotlin oracle was removed; the Go harness compares
  bytes and `config_golden.py` validates fixtures, envelopes and SHA-256.
* **Fixes on the way.** A15 no longer requires the retired routeId; the
  per-user mixed port is persisted before the build; selector members the core
  rejects are dropped; Java-only name filters fail loudly; IDN punycode and the
  relaxed duration grammar match Kotlin.
* **JSON editor schema.** The Flutter JSON editor ships its own copy of the
  sing-box schema, and only the app copy was regenerated: after the 1.4.5 pin the
  editor was 196 nodes behind and still offered removed keys. `--only=schema`
  now writes both copies and `--check` compares them; CI runs ThroneCore before
  the AAR and syncs the file, so the editor always matches the kernel it ships
  with.
* **Kernel 1.4.5.** The upstream pin moves to Throne `46e0691a` and its sing-box
  base `d1ea6bc3`, built with Go 1.27.4. The maintained `sing-box-ext` fork was
  rebased as `v1.15.0-ext.11` (VLESS encryption, XHTTP, mKCP and REALITY kept);
  `core/mobile` and `core/gen` are unchanged upstream, so the bridge overlay
  needed no edits. Unmeasured speed-test rates now report N/A and upload bodies
  are larger.

**Verification**: `flutter analyze --fatal-infos` clean, 1259 Flutter tests,
520 JVM tests (the model-oracle parity tests went with the model; the Go suite
and the frozen profile corpus keep the byte gate), `assembleOssDebug` passed,
Go `mobile` tests (excluding the pre-existing Windows
`TestParseProfileRequest*` path-escaping failures) and the 50/50 corpus + 56/56
started-config + 5/5 buildTest golden suites passed, and the action, channel,
platform, settings, legacy, FFI, bindgen and core-patch audits are green. No
device matrix was run.

#### 4.17.4

The connections screen and the traffic ledger read the core directly now. The
loopback Clash API is no longer on their path.

**Changes**

* **A core connection feed replaces the HTTP poll.** Three new action-bus
  methods — `connectionsWatch`, `connectionsClose`, `connectionsCloseAll` —
  read the same `trafficcontrol.Manager` the box owns. The core shapes each row
  (id, timestamps, addresses, process, chain, rule and totals), computes the
  per-second rates from the cumulative counters, keeps a 200-row closed ring
  and pushes a `connections` event. The page asks for rows only while it is on
  screen (1.5 s); parking or closing it stops the feed. An idle tunnel's
  unchanged rows are sent once, not every tick.
* **Traffic attribution moved into the core.** `trafficDeltas` is computed
  every 5 s from the live trackers and the core's closed ring. A connection
  that opens and closes between two ticks is now included from the ring — the
  old 5 s HTTP poll could miss it entirely. The top-128 hosts/nodes/rules/apps
  shape is unchanged, so the ledger and its stored documents need no migration.
* **The connections screen no longer has an API switch.** Its empty state is
  only “tunnel is not running”; the Enable / Reload prompt, reachability
  probe and port diagnostics are gone. Closing one connection or all of them
  goes through the tracker over the action bus (`closeAll` still resets the
  network manager, matching the old Clash API behaviour).
* **The Kotlin feed is retired.** `ConnectionsSampler`, `TrafficAggregator`,
  the two-second connection-count poll and the `connections.*` /
  `trafficStats.watch` channel arms are deleted (about 740 lines, tests
  included). `FlroneApi` is now only the optional Clash API client used for
  in-place selector switching; `enableForLiveSelection` keeps that fast path
  available when the user has never disabled the controller. The dashboard
  count comes from the driver's FLS1 status frame.
* **The Requests status strip now clears the floating bar.** The page's fixed
  segmented control was laid out at the top of the body, under the status bar,
  while its list added the app-bar inset a second time — the strip and the
  first card were separated by a blank band. The strip carries the page inset
  now and the list starts flush under it.
* **Feed lifecycle.** Dart serializes and deduplicates watch demands, re-arms
  them after a service-engine reconnect, and drops unchanged snapshots; a fresh
  rows watch resets the core's rate window and sends one immediate snapshot.

**Verification**: `flutter analyze --fatal-infos` clean, 1069 Flutter tests
passed, Go `mobile` tests passed (excluding the pre-existing Windows-only
`TestParseProfileRequest*` path-escaping failures), the JVM suite and
`assembleOssDebug` passed, and the action-contract, channel and core-patch
audits are green.

#### 4.17.3

This round syncs the vendored Prism UI layer to upstream `cae9a435` (44 commits
past the v0.1.3 tag, 2026-11-25) and carries the app-side follow-through. The
baseline and the per-file inventory move with it.

**Changes**

* **Prism UI: the iOS 27 inset grouped list.** `list.dart`, `list_selected.dart`,
  `list_row.dart`, `list_text.dart` and `metrics.dart` now size a row from one
  place for every text scale: the card's tap target is never under the row, a
  short row keeps its padding as its text grows, a row stands as tall as its
  padding and its text, and a separator starts at the list inset. The list reads
  its title/value/subtitle styles from `ListTextScope`; the app's duplicate
  `ListRowValue.listValueStyle` extension is gone in favour of the kit's
  `context.listValueStyle`. `PrismReorderableListView` takes its foot line as a
  string (`footer: '…'`), not a widget.

* **New shared modules.** `ConnectedButton`/`ConnectedButtonGroup`/`ConnectedButtonBar`,
  `ProportionBar`, `ListTextScope`, `RouteScope` and `TableLayout` are vendored,
  so `prism_ui.dart` is now the upstream barrel and the tree holds all 149 kit
  files. Nothing in the app draws them yet; they arrive with the sync.

* **Transitions and navigation.** Deferred pushes snapshot a card route before a
  drag-back starts, a covered card route clips to its uncovered strip (and stays
  unclipped through a leading overdrag), a page finds its route without caring
  whether it is covered, and a route pushed behind a spinner waits on its data.
  The navigation dock takes iOS 27's destination spacing and pointer hit
  testing, and stops five destinations at the widest phone's row.

* **Menus and effects.** A popup item can carry a `detail` string drawn after
  its label in the secondary, tabular style, and the menu measures that column.
  A collapsible group unfolds as one block on the iOS outline spring, settles
  a no-motion fold, and shows its count bare. The liquid glass shader and its
  capture take upstream's current rim/pane work.

* **Sync mechanics.** 21 files were taken as-is, 16 went through a three-way
  merge (four by hand: `card.dart`, `list_selected.dart`,
  `bar_item_presence.dart`, `segmented_control.dart`), and five missing files
  were added. Two local patches were dropped because upstream took the same fix
  (`segmented_control.dart`'s reduced-motion durations); the rest are intact:
  the `pressTint`/`statesController` stateless rows, the bar item's paint-time
  `shouldPaint` gate and `LiftedBarItemScope`, the popup's lifted-item anchor
  fallback, the shader asset path, and the `rendering.dart` imports Flutter 3.47
  needs. `appBarActionInset` now takes the context as well as the compact flag;
  the app-authored scaffold call sites follow.

* **Verification.** `flutter analyze --fatal-infos` is clean and all 1039
  widget/unit tests pass on the CI-pinned Flutter 3.50.0. The segmented-control
  motion test now checks the new fractional pill (`TweenAnimationBuilder<Rect?>`)
  at the same 250 ms / zero under reduce motion. Building with a 3.47 SDK
  rewrites `pubspec.lock` against the older `test_api`; the committed lock stays
  on the 3.50 resolution.

* **The project is Flrone everywhere.** The GitHub repository is now
  `yuedaochangmendian/flrone` (old URLs redirect) and the local checkout moved
  to `E:/hu/work/flrone`; the 142 linked worktrees' gitdir links now point there
  and the temporary junction at the old path is gone. `UpdateChecker.REPOSITORY`,
  the About page, README badges, AUTHORS, SECURITY, the issue templates and the
  release/governance/local-build scripts now name the new repository — 17
  tracked files in total. The Android package id stays `com.throneflclash`.

* **The local build launcher accepts the migrated toolchain.** `local-env.sh`
  normalizes Windows-style user paths before exporting them (JAVA_HOME/
  ANDROID_HOME/NDK to MSYS form, GRADLE_USER_HOME to forward slashes), so the
  keytool/apksigner steps no longer fail when the persisted variables live under
  `E:\hu\toolchain`.

* **Two hand-written Prism clones give way to the kit.** The dashboard's
  outbound-mode row draws `ConnectedButtonGroup`/`ConnectedButton` instead of
  its private `DashboardConnected*` copy, and the memory card's split bar is
  the shared `ProportionBar` instead of `MemoryBar`; both clones are deleted.
  Geometry and motion are unchanged (3 px group spacing, 240 ms selection, an
  8 px bar with a 2 px gap). The auto-selector's visibility poll asks the kit's
  `routeOf` rather than `ModalRoute.of`, so a covered page no longer rebuilds
  it. The Prism sync had already removed the app-side list-text helper, and no
  page needs a resizable table yet, so `ListTextScope` and `TableLayout` stay
  kit-internal for now.

* **The UI no longer rebuilds on unrelated kernel ticks.** `BoxController`
  publishes a change source per `BoxAspect`; the 23 Riverpod field providers
  subscribe only to the aspects that can change them instead of the all-aspect
  bridge, and the remaining broad `watchBoxState()` sites on the settings,
  speed-test and configuration pages were narrowed to scalar providers. The
  Proxies page watches a structural test-session summary (running + `id:phase`)
  instead of the whole 5 Hz session map, so progress-only relays no longer
  repaint it. A new `rebuild_isolation_test` pins the boundaries.

* **The hot bridge feeds are packed.** The 1 Hz status snapshot now travels as
  an 81-byte `FLS1` binary frame (the JSON return value stays for the heartbeat
  and the JSON push remains available as a compatibility seam); speed-test
  progress sends one full frame per tag and only changed fields afterwards,
  with Dart merging deltas back into full snapshots before delivery; and the
  outbound catalog is cached per state revision. The duplicate
  `updateNotificationChannels()` call at startup is gone.

* **The control plane is single again.** The dead `speedTestSessionVisible`
  action-bus method is deleted end-to-end; its UI-feed visibility signal stays
  on the `groups.testSession.visible` channel so it keeps working with no core
  attached. The outbound catalog no longer falls back to a second
  `groups.nodes` channel read of the same Dart-owned `profiles.json`: a missing
  document is now an honest error, not a silently empty picker. The `ffiMode`
  arbitration gate and the channel/kernel log merge stay (both are live).

* **The service engine trims the Go heap on its own.** After a core stop, or
  when the runtime retains more than 512 MiB with over 25% idle heap, the
  service engine runs a full `forceGC` at most once a minute; the UI memory
  card remains display-only and the existing `onTrimMemory` path is untouched.
  Errors never block a stop/reload.

* **Rule edits are incremental.** `getGlobalRules` now returns a `version` and
  an `etag`; the editor saves one `saveGlobalRulesPatch` (added/updated/deleted
  plus an explicit order) against the version it loaded instead of shipping the
  whole table back. A stale base is refused with the current version/etag, the
  editor merges the external changes into the draft and asks the user to review
  rather than silently overwriting; restores bump the revision. The document is
  schema v2 (v1 files still read). For a 200-rule, 46-key table one edit drops
  from ~286 KB round-trip to ~1.6 KB.

* **The core build accepts an opt-in PGO profile.** `build-cshared.sh` takes
  `PGO=auto` (uses `core/cgoentry/default.pgo` from the patched checkout) or
  `PGO=<path>`; an explicit build with a generated profile succeeds, but no
  profile is committed and default builds are unchanged. `docs/perf-kernel.md`
  documents the arm64 capture path and the 3-run throughput/CPU comparison
  required before adopting one.

* **The memory card reads on one line.** The App/Core legend is one row with
  ellipsized values, and the `(runtime)`/`(host)` qualifier is gone from the
  card and the detail sections. Imported subscriptions now default to a daily
  refresh (1440 minutes; the editor keeps a 15-minute floor).

* **The architecture audit removed its dead surfaces.** Deleted the orphaned
  GroupSettings page and its Kotlin backend, the request-inspection
  `http_message` helper, eight callerless `BoxController` wrappers, the dead
  `boxChanges`/`boxState` providers, the `RequestsPage` alias, three producerless
  UI events, the `FlroneActions` interface, `RouteShare`, two callerless profile
  helpers and five unread capability flags. `channel_audit` now scans the
  service-engine `host.call` boundary and every channel in the tree, and the
  architecture docs no longer claim deleted code is current.

* **The generated bridge is reproducible.** `bindgen.py`'s runtime template now
  emits the checked-in `bridge_runtime.go` byte for byte (the 4-slot callback
  table and platform-request path, FLS1 status frames, delta speed frames and
  the log pump), and the other five generated artifacts reproduce through the
  full bindgen → gofmt → prune pipeline. A new `bindgen_check.py` gate (run in
  CI) fails on any drift instead of leaving the template to rot.

* **The Kotlin host no longer exposes a second kernel-owner surface.** Removed
  the callerless `CoreInstance` pause/wake/reset/auto-selector/status methods,
  their `host_call` arms, and the unused `LiveStats` recorder; `BoxInstance` is
  now only the config-capture helper `FlroneKernel` consumes. The test-only
  `PlatformRequestRouter` mirror is replaced by an injectable
  `PlatformRequestDispatcher` that the test drives directly; the dead
  `service.reload` host arm, the empty capability-prefix machinery and the
  call-site radius literals are gone too.

#### 4.17.2


This round: the kernel moves to the current Throne pin, the log screen is
trimmed to reading and exporting, Connections becomes Requests, and the
update flow is tidied up.

**Changes**

* **Kernel: Throne `bdc8be00` + `sing-box-ext` v1.15.0-ext.10.** The fork was
  rebased onto the new Throneproj base while keeping VLESS Encryption, XHTTP,
  mKCP, Juicity and ML-DSA REALITY; the removed `sing-tun/dnsinfo` import is
  gone. The core overlay was rebased rather than frozen, so `QueryConnectionCount`,
  URLTest `inconclusive` and the scan/WARP/VPN-auth RPCs survive, with an
  Xray-free shim for the fork's Android surface. Three c-shared ABIs were rebuilt
  from a fresh checkout using the published tag, and the sing-box option schema
  was regenerated.
* **Connections becomes Requests, phase one.** The page keeps its route and feed
  lifecycle but is titled Requests: rows are bucketed by minute with counts, an
  All/Active/Failed selector counts the searched set, and closed rows show their
  duration plus any failure reason in the payload. Search, the app/outbound/rule/
  protocol filters, parking and route-motion hold are unchanged. The core only
  stamps `closedAt`, so Failed means closed; the reason parser has a seam for a
  richer host field.
* **The log screen is down to reading and exporting.** The lifecycle/UI-stall
  recorder (FrameWatch's persistent frame callback and 25 ms loop) and the
  page's recording-level picker are gone; both tails record at the General → Logs
  level, with no second logcat level to drift. Search, level facets, the 5,000-row
  tail (10,000 while paused), structured route/dial rows, pause-on-scroll, clear
  and export stay.
* **Update controls and notes.** The version badge is the sole update entry on a
  tidy About page; a release without an APK opens its release page. The update
  dialog reads both changelogs at the offered tag, lists 简体中文 · English
  README-style and folds a long note behind Show more / Show less. The GitHub
  release body uses the same language navigation with both `<details>` blocks
  collapsed by default.
* **Profiles/Nodes switching.** The two modes are one finger-tracked `PageView`
  with a 300 ms easeOut bar-switch animation and a 700 ms flash; the node bar
  keeps both the switch and a sort that reorders the current node list.
* **A covered tab's clock stops ticking.** `TickerMode` does not stop a plain
  `Timer`; the status card now reads `PageActivityScope`, stops while covered and
  re-syncs on return.
* **Upgrade tooling.** `core_pin_report.py` reports pin/ext drift and
  `docs/core-upgrade.md` records the overlay, ext and three-ABI gates.
* **New-core actions.** The action bus exposes `batchTraffic` (per-tag counter
  deltas in one call), `setScreenOff` (auto-selector probing follows the app
  lifecycle) and `queryConnectionCount`. The batch traffic and connection-count
  APIs are exposed but not switched into the dashboard, which already consumes
  Status snapshots and a host push. `URLTest inconclusive` does not cross the
  mobile bridge and is not shown.
* **VPN sign-in.** OpenVPN/OpenConnect challenges arrive as Go → Dart
  `vpnStatus` pushes and open a sheet for credentials, secret, message, open-url,
  form and browser kinds, with masked fields, deadlines and submit/cancel. A
  dashboard hint reopens a queued prompt. Answers are never logged or persisted.
* **Tidy Tools.** The one-shot Network check is removed completely (Go action,
  Dart facade, page, tests, entry and translations). The Network toolbox now
  has three real tool cards plus one Tool settings page for all nine parameters;
  the three entry Advanced settings shell page is gone, its rows live on Core.
  The Tools entry reads Requests, and Backup/Access control follow the host
  capability manifest. Connectivity settings opens as a full page with its
  parent's bar instead of the sheet transition, and the connectivity card's
  decorative bottom-right chevron is gone.
* **Kernel memory accounting and release.** The core exposes `runtimeMemory`
  (Go heap/stacks/runtime spans, process RSS, GC count and goroutines) and
  `forceGC` (light `runtime.GC()` or full `FreeOSMemory`, default full). The
  Memory page now splits the process into App and Core (runtime) instead of
  calling Android's native PSS the core, and its release button trims both ART
  and the Go heap with a freed-bytes report. Android's moderate trim levels take
  the light collection; complete/low-memory take the full one. The core also
  collects before building a new box and releases pages after a start or the
  last stop, so a profile switch no longer leaves the old heap resident.
* **Device doze, logs and measurement.** `setScreenOff` is back to the
  auto-selector hint only. Device doze is a separate `setDoze` action driven by
  Android's screen-off + DeviceIdle state (3 s debounce), which pauses/wakes the
  running instance and persists across a new instance. The Go log sink's
  info/debug/trace lines stream only while the log screen is open; the
  visibility writes are serialized so a quick open/close cannot leave the sink
  verbose. `tools/perf/kernel-memory.sh` samples PSS/RSS/threads/CPU on a real
  device, with `docs/perf-kernel.md` describing the three scenarios.
* **Lifecycle and release hardening.** BootGate now holds a blocked automatic
  start even when the engine was prewarmed/reused; `DefaultNetworkListener`
  isolates a throwing listener; the local DNS exchange has a 5 s bounded wait
  with one-shot completion; the VPN auth watcher re-arms for each core run and
  system Back cancels a challenge; WebDAV clear writes a tombstone and clears
  the legacy rows. The core patch audit now runs on warm tree caches, preview
  reuse refuses a tag that points at another commit, preview pruning is scoped
  to the current version line, and the F-Droid prebuild uses the pinned
  snapshots plus the dashboard slim step.
* **Phase 1/2 hardening.** Action requests carry their caller's timeout across
  the engine link; `forceGC` requires an explicit full/light level; a cached
  engine whose start cannot be delivered is marked failed and rebuilt on the
  next start; malformed action wires fail locally. The core serializes lifecycle
  and GC boundaries, drops the positional rule-id fallback and locks the Setup
  globals. Android closes the TUN fd on abrupt destroy, preserves silent-start
  flags across sticky restarts, moves interface retries off the callback thread,
  guards JNI platform requests and trusts only launcher/system callers for
  shortcut toggles. Settings overlay/restore events, auto-selector pin refresh,
  atomic document writes and backup preview node counts are fixed. The log page
  merges tails incrementally, Connections caches minute cells and indexes detail
  by id, Connectivity runs are serialized, and covered pages stop sampling.
* **Docs/CI.** A F-Droid flavor compile job, an exact service-events channel
  budget, corrected ext.10/log-ring/toolchain docs, and documented branch
  protection steps.
* **Legacy Room chain removed.** The one-time read of the retired `sager_net.db`
  (`LegacyRoomReader`, `data.legacyRows`, `SettingsJsonStore`'s legacy seed) and
  the Dart migration/repair path (`migrateConfigurationsFromRoom`, `fromRoom`,
  `reMigrateFromRoom`, the backup page's rebuild action) are gone. A missing
  profiles/settings document is now simply an empty document; upgrades from
  pre-document installs are no longer migrated (restore from a `.thrbackup`
  remains the supported path). The THRN backup-container path is unchanged, and
  the retirement audit treats every removed symbol as a hard regression if it
  returns.
* **Redundant structures removed.** The duplicate UI settings document layer
  (`ui_settings.json`/`preferences.json`, `LegacyDocumentSeed`) is gone:
  `HostFactsStore` now owns only `host_facts.json`, and `settingsWire` reads
  SharedPreferences + Throne settings directly. The WebDAV legacy fold and its
  tombstone were removed with the Room chain. The unused `batchTraffic` /
  `queryConnectionCount` actions, the `dashboardReleaseMemory` alias and the dead
  `throne_suspend` C export were deleted (22 actions, 34 live exports).

**Tests**

* Full suite: 1039 green with `flutter analyze --fatal-infos` clean (declarations
  drop with the deleted legacy-migration suites); the JVM suite
  is green too. Three c-shared ABIs were rebuilt from the published ext.10 tag;
  contract, symbol, action, settings and channel audits all pass. New tests pin
  the bilingual release dialog, the covered-tab clock, the Requests grouping and
  status facets, the node-order sort, the doze truth table, the BootGate start
  matrix, the network-listener/DNS completion helpers, the VPN watch armer, the
  WebDAV clear tombstone, engine liveness, action timeout propagation, the
  incremental log merger, the Connections cell cache, the Connectivity run queue
  and the explicit dashboard/memory contracts.

#### 4.17.1

The global rule table's editing round is safe now.

**Fixes**

* **Unsaved edits no longer vanish on back.** The global rules page keeps a clean baseline next to its in-memory list and wraps itself in `BoxEditGuard`, so a system back or sheet close with pending changes asks before discarding. A successful save resets the baseline.
* **Every delete keeps its own undo snapshot.** Two quick deletions no longer make the older banner restore the newer deletion's list (which silently lost a rule); each banner captures the list as it was before its own delete.
* **A slow load cannot overwrite newer edits.** Loads carry a generation token, saves invalidate in-flight loads, and every edit control is disabled while a load or save is running.
* **The reorder handle is honest.** The rule list is a plain column with no reorderable ancestor, so its `SortHandle` looked draggable but did nothing; it is removed and the row's Move up / Move down menu is the single, working reordering path.
* **Rule fields are validated before save.** With external import gone, manual entry is the only way in: IP CIDR values, ports and port ranges, regular expressions, override port and fragment fallback delay are checked as typed. A failure names the offending field and value inline, keeps the edited rule intact, and blocks the save. Seven pure-Dart tests pin the checks.
* **Group-settings pickers guard their callbacks.** `await showOptionSheet` results are applied only while the page is still mounted, matching the test panel's existing guards. The rule-set picker comments now describe the catalog as unfiltered (URL safety is the core's call), and the new validation label is translated.

**Tests**

* Three widget regressions cover per-delete undo, the unsaved-edit prompt, and leaving cleanly after a save; the full suite is 954 green with `flutter analyze --fatal-infos` clean.

#### 4.17.0

Routing is one table now. No profiles, no import paths, no legacy fallbacks.

**Changes**

* **One global rule table replaces route profiles.** The kernel owns a single
  `documents/global_route_rules.json`; Go is its only writer and keeps the versioned,
  atomic document write. The Routing screen is now one rule list instead of a list of
  profiles: add, edit, reorder, disable, bulk-add and delete with undo all act on that
  one table. The thirteen route actions collapse to three (`getGlobalRules`,
  `saveGlobalRules`, `deleteGlobalRule`), and the per-profile rule lists, current-profile
  marker, profile CRUD, remote profile updater, subscription route bindings and
  per-profile opt-out are gone.
* **The build no longer needs a stored route profile.** `RouteManager` always starts from
  the built-in in-memory Default profile and attaches the global rules, so
  `ConfigGenerator` still produces `route.rules` / `route.rule_set` / `route.final`
  without a `route_profiles.json` document. The upstream kernel pin is untouched — its
  Android build compiles only `core/mobile`, not the desktop C++ `RoutesRepo`.
* **External import is gone.** The JSON/sing-box fragment import, the DNS-rule import,
  the bundled country preset download and the share-link codec are removed. Rules are
  created in the editor only.
* **No legacy-format fallback.** An install carrying the retired `route_profiles.json` /
  `route_rules.json` starts with an empty table; backups produced by older builds no
  longer merge their per-profile rules — a container without the single global table
  leaves the live table untouched. ADR 0006's Room-to-document migration for
  profiles/groups/settings/markers remains, since that is user data, not route import.
* **Contracts and docs follow the model.** `settings_schema.go` is regenerated (141
  keys), `action_contract.py` holds Go and Dart to the three route methods,
  `channel_audit.py` drops `state.setCurrentRoute`, `legacy_reader_audit.py` now forbids
  any route-document migration, and the routing spec, signing policy, contributing
  guide and roadmap describe the single table.

#### 4.16.4

The health-check round: data safety, build correctness and a few stale edges.

**Fixes**

* **System auto-backup no longer promises what it cannot keep.** ADR 0005/0006 moved every live datum to Dart-owned JSON under `<filesDir>/documents/`, but the backup rules still whitelisted the retired `sager_net.db` — a file a fresh install never creates — so a cloud restore silently recovered nothing (and could carry an old plaintext credential). Auto-backup is now disabled; the app's own `.thrbackup` / WebDAV backups remain the supported path. The leftover `androidx.room.MultiInstanceInvalidationService` manifest entry goes with it.
* **Catalog refreshes can no longer lose a wakeup.** `FlroneBridge.scheduleRefresh` checked `isActive` and launched in two separate steps, and a notification landing between the drain loop's last check and the coroutine's completion was recorded but never consumed. A single-lock `RefreshDebouncer` now owns the in-flight/pending flags, with JVM tests for concurrent coalescing and the end-of-pass window.
* **CI and releases see the renamed module again.** Both path filters still named `bboxmodel/`, which became `flronemodel` in the brand pass; a PR touching only that module skipped the build and the release. A new `workflow_path_audit.py` checks every Gradle module against both filters so a future rename cannot silently reopen the gap.
* **Gradle 9 wrapper upgrades are now blocked at the source.** AGP 8.13.2 uses Gradle's `InternalProblems` internal API, removed in Gradle 9.6.0; the dependabot PR to 9.9.2 turned `Unit tests and debug build` red. `dependabot.yml` ignores major wrapper updates until the plugin stack is migrated.
* **The routeprofiles snapshot is reproducible.** The CI action fetched the moving `rule-set` / `profile` branch heads; both are now pinned to fixed commits (`SRS_REF` / `PROFILE_REF`), like `THRONE_CORE_REF` and `DASHBOARD_REF`.
* **Late async results no longer touch disposed Flutter pages.** The route-import clipboard paste, the three test-panel selectors, and the update-badge check now guard their `setState` with `mounted`. The dashboard clears a stale "Update available" offer when a later check reports up-to-date, clearing logs reports failures instead of swallowing them, and "Update all" counts successes by profile name so unnamed reports cannot skew the total. Widget tests cover each path.
* **Stale branding and dead code.** The About page credits FlClash 0.9.4 instead of a hard-coded 0.9.2 commit, log export writes `Flrone.log`, and the unused `decodeJsonInBackground`, `Timer? _poll` and `DESTINATION_LINE` are gone.

**Docs**

* `SIGNING-POLICY.md` now describes the real single release path (`workflow_run` prerelease + explicit `stable-release.yml` promotion) instead of a retired `workflow_dispatch` / `PUBLISH` / tag-push flow; `CONTRIBUTING.md`, the toolchain notes, the roadmap and the governance checklist are brought back in line with Flutter 3.50.0, the restored stable releases and the current baseline.

#### 4.16.3

Routing toolbar menus keep their place after an editor closes.

**Fixes**

* **The overflow menu no longer jumps after returning from an editor.** While a page transition runs, the toolbar's action buttons are lifted into the root overlay; their child is laid out at the overlay's origin and only painted at the slot. A menu opened from that lifted copy could anchor at the wrong edge and move once the bar settled. Anchors inside the lifted action copy now resolve as unresolved and use the existing bar-end fallback, so the menu opens where the overflow button rests and stays there. Title menus are not marked and keep anchoring at the title.

#### 4.16.2

The log screen is readable again from top to bottom.

**Fixes**

* **The log rows clear both tails.** The toolbar action now empties the kernel's `core.log` (including the in-process FFI kernel rows) and the Android logcat ring after one confirmation, instead of leaving the kernel tail behind. The action is offered when either tail has rows.
* **The list starts below the floating bar.** The rows no longer scroll under the title/search bar; the page leaves its top inset above the list, and the reversed list still opens on the newest line.
* **Every row carries its level tag.** `trace`, `debug`, `info`, `warn`, `error`, `fatal` and `panic` are shown as compact labels again; warnings and errors use the warning/error tone so a long tail can be scanned.
* **The log list uses Flutter's `ListView`.** The external `SuperListView` was the only list engine in the app and its internal null assertions ran on every empty/rebuild transition; the standard lazy list covers the same bounded ring without that path. The scrollbar hint also guards an empty row snapshot.

#### 4.16.1

The subscription card's remaining chain from fetch to details is tightened.

**Fixes**

* **A save made while the previous save is still running is no longer dropped.** The configuration page's 500 ms debounce now queues one follow-up save instead of returning, so a name, URL or switch change typed during a save still reaches the host.
* **Saving a subscription only refreshes it when its URL changed.** Renaming a subscription, toggling auto-update or changing the interval no longer downloads the body again; the update scheduler is re-planned after every subscription save.
* **The details quota reads the raw bytes and expiry.** `trafficUsed` / `trafficTotal` / `expiryAt` replace parsing the host's localized strings, so the remaining figure, the expiry and "Permanent" stay exact. The preformatted strings remain only as a fallback for an older host.
* **The expiry chip measures the title.** The FlClash rule (the chip gives way before the title drops below half the row) is now measured with the real title and chip widths instead of a fixed 160 dp cutoff.
* **Unlabeled gzip/zlib subscription bodies are decompressed.** A panel that omits `Content-Encoding` no longer reaches the parser as garbage; the 128 MiB decompressed cap refuses a bomb.
* **`Content-Disposition` supplies the fallback subscription name.** The order is now `Profile-Title` → `filename*` / `filename` → URL host, matching FlClash's naming fallback.

#### 4.16.0

The configuration and proxies screens catch up with FlClash's Prism layouts.

**Changes**

* **Subscription cards look like FlClash's.** The expiry is a chip beside the name (`YYYY-MM-DD`, primary tint, error tint once it has passed) and the subtitle is the used / total figure (`175.5GB / 200GB`, one decimal, no space), with the update age and the selection check on the trailing side. The host now sends the raw `trafficUsed` / `trafficTotal` / `expiryAt` fields, so the card formats them itself; a provider without a quota falls back to Remote / Local.
* **The configuration page edits in place.** Name, URL, auto-update and interval are editable on the page itself and save on a 500 ms debounce (the switch saves immediately); the top-right pencil is gone and only the subscription refresh remains. Validation errors stay on the page and a failed save is reported there.
* **The proxies display settings are a Prism form.** The sheet opens as a titled form sheet (no empty forehead) and every exclusive choice is the full-width `SegmentedControl`; the connectivity page's category filters use the Prism `Chip` instead of a Material `FilterChip`.

#### 4.15.1

The 4.15.0 preview line lands as a stable release: the connections/dashboard fixes, the
single-node import and REALITY corrections, the Bettbox toolbox and the subscription-card
additions, plus one vocabulary and brand pass over the app's own code.

**Fixes**

* **The route card's edit and menu buttons no longer drift.** They were vertically centred against the whole card, so the remote detail line that arrives after the list (and the update bar while a profile refreshes) moved them down with the card's height. They now sit on the title row, where the card's growth cannot move them; a layout test pins the action button to the title's centre.
* **Every bulk event was zero bytes.** Flutter 3.50's `StandardMessageCodec.encodeMessage` returns its buffer *positioned after the bytes* (it allocates, writes and returns without a flip); `BulkWire` read from that position, so the connections list and the logcat feed were always sent as an empty payload. The original symptom was a bare `Message corrupted`; after 4.15.1 started dropping undecodable frames the connections page simply stayed empty. The encoder now normalises the buffer (flip only when nothing remains) and a JVM test decodes the produced bytes with the same codec, which also checks there is no trailing garbage.
* **An empty connections list now says why, and can fix itself.** The page asks the host for `connections.state`: a stopped tunnel is named as such, a switched-off Clash API gets a one-tap Enable (it writes the port and reloads the core), and an enabled-but-silent API shows its address, port and HTTP error with Retry. The host skips the request entirely when the API is off and keeps the poller's last failure for the state.

* **A bad bulk frame is dropped, not shown as "Message corrupted".** The byte payloads of the connection and log feeds are copied when they arrive (the codec hands back a view into the event envelope), a frame that does not decode is skipped with one diagnostic per feed instead of a banner per tick, and the host no longer sends an empty bulk frame when a value encodes to nothing. The next 1.5 s tick rebuilds the connection list, so a single bad frame costs one refresh.

* **A single-node import ends on the node page.** The profile form no longer asks for a target group — the host always puts a single imported node into the single-node container, so the question only blocked the save — and it switches to the node page before the sheet pops.
* **Editing a single node keeps its protocol.** A bare typed outbound is parsed as one node instead of being wrapped as a Custom configuration, so saving an edited node no longer changes its type.
* **A node selected outside the proxies page survives a reopen.** The proxies page replayed its own per-configuration memory over the host's selection, which reverted a node picked on the single-node page (or by a notification) as soon as that configuration was shown or the app was reopened. A native selection that is not the group's first member is trusted and written into the memory, and the node page records its pick there too.
* **REALITY derives the auth key from the standalone X25519 share.** Xray and sing-box REALITY servers take the key from the ClientHello's standalone X25519 share when one is present and only fall back to the X25519 half of the hybrid X25519MLKEM768 share otherwise; Xray's client selects the same way. The extended kernel's previous choice preferred the hybrid's key whenever ML-KEM was advertised first, which diverges from every reference server. A failed verification now also logs which share was used.
* **REALITY works with fingerprints that predate ML-KEM.** Xray-core v26.9.8+ REALITY servers reject a ClientHello without the hybrid X25519MLKEM768 key share. Only the Chrome presets offered it, so a REALITY node set to firefox, safari, ios, edge, android, 360 or qq (or `random` when it picked one of them) received the fallback certificate and reported "reality verification failed" with `hybrid share present: false`. That fingerprint's ClientHello now gains the group and the key share, keeping everything else it defines; Chrome keeps its untouched fast path, TLS-1.2-only presets and randomized/custom fall back to Chrome, and the failure log names the fingerprint beside the two shares.
* **A second "Default" group is adopted instead of duplicated.** A document whose last group was deleted gets a group with no stored name; it renders with the localized default label, but the single-node container check only compared the stored name, so the first import created a flagged "Default" beside it and the pickers listed both. An unnamed local group now counts as the container (an import backfills its flag), and the node page removes extra empty containers, keeping the one that holds nodes.
* **The network toolbox speaks the app's language.** The Bettbox cards rendered their titles from the English keys directly; they now go through the translation table, so 测速 / 连通性测试 / 流量统计 / 节点测试 replace "Speed test" / "Connectivity test" / "Traffic statistics" / "Node tests" (and the two settings cards likewise).
* **The tool sheets are Prism forms, not bare lists.** A bare bottom sheet still reserves the compact sheet bar's height, which showed as a large empty forehead above the first section; each tool's settings now open as a titled form sheet with the standard close button, and the traffic sheet likewise.
* **The node editor no longer offers Multiplex.** The section and its derived state were removed from the outbound editor (an existing `multiplex` object in a node's JSON is left untouched). The TLS fragment row is a switch now instead of a text field, matching the boolean the model stores.
* **The proxies page owns "Clear test results".** The profile card's long-press menu loses that entry, along with "Clear traffic statistics" and "Group settings"; the proxies page's own overflow menu clears the visible configuration's test results.
* **Subscription cards show what is left.** The quota line reads `Remaining 87.7 GB · Expires Nov 30, 2026`; a subscription the provider did not date reads `… · Permanent`, an unlimited provider shows `Remaining Unlimited`, and a local profile still shows no quota line.
* **An unnamed subscription names itself.** The add/edit form no longer requires a name for a subscription: a new one takes the server's `Profile-Title`, then its URL host (`www.` dropped); an existing one whose name was cleared falls back to the URL host.

**Changes**

* **The connectivity card is a service-status card.** A header with the verdict chip ("All available" / "N failed") and the refresh button, then a two-column grid of up to four pinned services, each cell carrying its artwork, name and latest result — latency, limited/flagged, not unlocked or failed. The full page is still one tap away.

* **The network toolbox is a Bettbox-style card grid.** The one-column settings list became a 92 dp card grid with wide and tall cards, icon boxes and watermarks, press tint, and each tool's settings in a sheet; the switches, traffic store and exit detection behind them are unchanged.

* **One vocabulary in the app's own code.** The Dart presentation, document and controller layers now call the two concepts by the UI's names — `Configuration` for a profile card and `Node` for a proxy entry — and the Kotlin sources carry the Flrone brand (`Bbox*`/`ThroneBoxBridge` files and classes became `Flrone*`/`FlronePlatformBridge`, `bboxmodel` became `flronemodel`). The compatibility boundaries stay untouched: `profiles.json`, the `profiles.platform` op, every wire/settings key, the FFI `throne_*` symbols and the Android package ids. `docs/naming.md` records the vocabulary and the boundaries.

* **The About page's version and licence badges are the entries.** Tapping the version badge checks for updates and the GPL-3.0 badge opens the licence page; the separate "Check for updates" button and the "Open-source licenses" row are gone. The credits name B-box for the early migration approach and Bettbox for the detailed feature reference.

* **The kernel link points at the maintained fork.** The About Core row and all three READMEs link `yuedaochangmendian/sing-box-ext` (Throneproj's base plus VLESS encryption, XHTTP, mKCP and REALITY); the credits keep the upstream sing-box entries.

**Features**

* **Traffic statistics, the whole chain.** A new Tools page records traffic from the core's cumulative totals and attributes it with a host-side poller: the connection list is read every five seconds, each connection's delta is split by proxy/direct and attributed to its destination, node, rule and app, and the app merges the deltas into a daily ledger (hour buckets, per-profile split, bounded maps). The page follows the reference layout: an enable switch (off by default), day/week/month with previous/next navigation, a total ring with upload/download and the proxy/direct split, rule hits, a domain/node ranking with site icons, and a settings sheet (record details, website icons, 7/30/90-day retention, clear data). A core restart re-baselines instead of counting a negative delta; the ledger persists every five minutes and on a lifecycle pause.

#### 4.15.0

The FlClash 0.9.4 / 0.9.5 round, filtered for what a Throne core can actually answer: the
connections list learns which app opened each connection, the dashboard gains a connections card
and an update-available notice, and rule-set maintenance becomes visible. mihomo-only features
(MITM, DNS query feeds, proxy and rule providers, icon sets, scripts) stay out.

**Features**

* **Connections, by app.** Each row shows the app that opened it — icon and label resolved from the process path (path → package, one cached lookup per distinct path, icon bytes shared with the access screen) — and tapping the label filters the list by that package. The row header also carries the protocol as a filter label, and the Active/Closed/All menu shows each option's count under the current search.
* **Connection details, grouped.** The flat key/value page is now Overview / Route / Process / Traffic; copy still exports every row.
* **Dashboard connections card.** A new card in the dashboard editor (off by default) shows the live active count from the core status, plus the closed count when this session has sampled connections; tapping it opens the connections page.
* **Update-available notice.** When automatic update checks are on, the dashboard checks once a day (the offer is cached for 24 hours; a failed check does not consume the day) and shows a dismissible notice that opens the same release dialog as About.
* **Rule-set status.** The routing settings page shows the automatic post-start rule-set update result — count, failures and time — instead of leaving it in the log only.
* **Search takes focus.** Opening the app-bar search now unfocuses any page field, focuses the search field and raises the keyboard; segmented controls follow the system reduce-motion setting, and the dashboard's outbound card is titled "Outbound" for room.

#### 4.14.1

Follow-ups to the 4.14.0 stable release: the B-box-only screens the audit proved unimplemented are
gone, and the review round landed its fixes.

**Removed**

* **The B-box-only screens are gone, not hidden.** Request capture, the terminal, remote sessions, crash/oom/power reports, the tailscale/openvpn/openconnect/usbip endpoints and taildrop were the half of the Tools page that Throne never answered — each was gated off by `Capabilities.kt` and, if forced open, every call ended at the bridge's `unsupported: This screen is not wired to Throne yet`. The pages, their `box_api` extensions, the controller state behind them (`toolState`/`inbox`/`ping`/`transfers`/`usbDevices`/`terminal`), the capability keys and their audit vouchers are deleted, so the Tools page lists only what the host answers (Connections, Logs, Connectivity test, the settings pages and About). One real defect fell out of the audit: the two test timeouts accepted `0` in the UI while the host only stores positive values.

**Fixes**

* **An audit round across the host, the transport and the UI.** `data.roomSql` refuses paths outside the app's own storage now (`BboxRoomSnapshot.confinedFile`); the authority document is fsynced before its atomic rename (a power cut could leave `profiles.json` empty while the migration gate skipped the re-import); action ids are a monotonic counter plus a per-engine nonce (two calls in the same microsecond could strand the first until its timeout); a WebDAV download is capped while streaming, because the whole container is buffered before any decoder runs; and a service-side action timeout reports `unanswered` instead of `failed`. "Restart required → Apply" now really restarts — the host's `app.restart` stops the service and relaunches, where the old `restart: true` flag was dropped and an `AppRestart`-level setting (the log buffer) could never apply — and the button reports a failure instead of going quiet. Clearing the Android log asks first, the rule editor's enum labels are translated, the Quick Settings tile reads its profile off the main thread, and the legacy WebDAV password is no longer mirrored into Room (the one-time upgrade fold still reads the old rows). `channel_audit` also fails on a `DYNAMIC_SITES` voucher whose file was deleted, which is how the taildrop entry survived the previous cleanup.

**Performance**

* **The WebDAV backup hash is linear again — and the hot lists stopped copying themselves.** The backup index's SHA-256 drained its buffer with `removeRange(0, 64)`, which shifts every remaining element on every block: quadratic in the container size, i.e. minutes of stalled isolate for a multi-megabyte backup. Whole blocks are now read straight out of the input by offset (only a sub-block tail is carried between updates, covered by the 1 MiB FIPS vector and odd-chunk tests). Alongside it: WebDAV response bodies accumulate through `BytesBuilder` instead of a growable list (the 256 MiB cap is now O(1) per chunk); the log window merges in one pass instead of ~5 copies of up to 512 rows per event; each settings control watches only its own key instead of the whole settings map; and launcher icons are cached per `package@lastUpdateTime`, so re-opening the access screen no longer re-resolves and re-compresses every icon.

**Changes**

* **The dashboard's Memory card now reads like FlClash's: the title is "Memory info", and the bar splits the process into the app and the core.** The core's native allocations are the core's share and everything else in the process is the app's, so the two figures add up to the total; the raw ART-heap and other-PSS figures stay as rows on the details page, where "Other" now sits under App. The details summary uses the same split as the card.

#### 4.14.0

A UI and kernel-health line: the Profiles/Proxies split is finished, the start button's long-standing freeze is gone at the root, the log screen became one stream with a silent level, and the transport stopped paying payload-sized costs on the frame thread.

**New**

* **Access control gains a smart selection.** One tap fills the per-app list the way Bettbox's 智能选择 does: in "proxy selected apps" it selects everything the host does *not* classify as a mainland app, in "bypass selected apps" exactly those. The classifier (`ChinaApps`) is a port of Bettbox's rules — a skip list of foreign publishers whose names would otherwise match, a mainland publisher/app prefix table (a dot boundary, so `com.miui` never claims `com.microsoft…`), then one cached package-manager query per install for the two signals a name cannot give: declared component names (a wrapper app embedding a mainland SDK) and the signing certificate's country (`C=CN`/`C=86`). It writes a draft like any other edit — Save still commits — and the name half of the rules is unit-tested.
* **The log screen is one stream now.** The source switch (all / kernel / android / previous session) and the per-row level badge — which also acted as a display filter — are gone: the two tails render merged in time order, each line exactly as written, with search, export, pause-on-scroll and the recording level left. The archive of the previous session is no longer fetched.
* **Recording level gains `silent`.** It is a client-side level: choosing it writes `panic` (the core's quietest accepted value) to the `logLevel` setting, tails logcat at `*:S` and drops the kernel lines this process filters itself, so nothing is recorded without inventing a value the config builder would reject. The label survives a restart because it is read back from the stored logcat level.
* **The Profiles screen has two modes: profiles and single nodes.** One bar button flips between the profile list (subscriptions and local configs) and the single-node list, the shape Bettbox's node library uses, and it switches the configuration with them: entering the node page makes the single-node container current (a running tunnel follows), going back restores the subscription the user was on, and the node list reloads on every switch. Single nodes live in their own container group, which the profile grid hides — a hand-imported link is never a profile card, and the Proxies screen draws that container's nodes directly (no group tab or header) while it is the current configuration. The node page lists each node with its type and last latency, selects it, opens the typed form, copies its share link and deletes it. Importing reads the clipboard through the same `ProfileImport` the profile editor uses — one share link opens the editor on that node, a list (a base64 subscription included) is added row by row with the importer's own refusals reported instead of failing the whole paste — and the toolbar's "New node" menu keeps the typed-protocol flow. The bridge adds two duties (`nodeList`, `nodeParse`) over the existing node CRUD; a widget test pins the mode/configuration switch, the hidden container and the list, and a JVM test pins the `single` wire flag.
* **Single-node imports land in the node list, not in a profile.** Saving one pasted link used to create the shared Default group as an extra profile card. Single nodes now go to their own container group: the node page (the second mode) shows them, the profile grid does not, and the host never creates a group as a side effect of a node import. The same container backs the node page's list, the clipboard import and the typed form, so "where did my node go" has one answer.
* **The Proxies screen is the Profiles screen's other half.** It derived its groups from the selection, so only the active configuration's group had a tab and every other profile was invisible there. It now carries one tab per profile, in the profile list's order, follows the configuration selection when that changes (a manual tab tap is not undone), and keeps the single-node container's direct-nodes mode: while one of its members is selected the page renders its nodes with no tab.
* **Long-press the network-speed card for diagnostics.** The panel reports whether the FFI driver is active, the kernel connection, the status/rate event counts and their ages, the current rates map, and the last dashboard totals — enough to tell a dead feed from a stopped counter without logcat.

**Performance and kernel**

* **Bulk feeds cross as one encoded payload, decoded off the frame thread.** The log tails and the connection list are the only events whose size follows the payload, and they used to arrive as a list of maps — decoded on the UI isolate, and `emit` posted them to the platform thread *after* the codec had encoded them there. The host now encodes one `StandardMessageCodec` message on its producing thread (`BulkWire`), and the UI decodes it inline below 50 KiB or on a background isolate above it (FlClash's `coreIsolateDecodeBytes`); the isolate wrapper is a top-level function so the closure cannot drag the controller's scope into the message (the offload lesson, now enforced by the call's shape). The three feeds also share one applier each instead of three inline `case` bodies, and the dead `logs.previous` wrapper — its screen went away with the log rewrite — is removed.
* **The kernel log tail crosses the isolate boundary as bytes, and only when a screen is watching.** A start's burst is one encoded string per batch (`receivedAt`, level, text joined by newlines) instead of a map per line — one copy instead of hundreds — and while no log screen is open the worker keeps a bounded ring and sends nothing; opening the screen replays it. The UI decodes the payload in a single pass.
* **A node tap switches the running core's selector in place.** The groups are selector outbounds, so `groups.select` now tries the clash-api's `PUT /proxies/{group}` first (group resolved by exact tag or a single `/<group>` suffix, member resolved against the group's own `all` list) and only falls back to rebuilding the config when that cannot be proven — API off, group not found, stopped core. The persisted selection is written either way, so the next start honours it, and the core log records which path ran (`select: live switch …` / the reload fallback).
* **The start button's remaining freeze was the kernel booting on the UI thread.** Flutter's Android embedder merges the platform and UI task runners (`merged_platform_ui_thread` defaults to enabled in the engine settings) and answers platform channels on the platform thread, so the service engine's Dart isolate ran every synchronous `ThroneCore.create`/`start` on the very thread that builds frames: the log showed one 303 ms `ui stall` bracketing `core started in 365 ms`, with no slow event, no frame work and no IPC lag — the sender itself was the busy one, so nothing was in flight to arrive late. The service engine now keeps its root isolate for the channel only and runs the kernel — `KernelService`, the FFI driver and the UI-facing IPC port — in a spawned isolate on its own VM thread; the kernel keeps its own isolate group and heap, so the GC separation the standalone engine bought is intact. A unit test drives `serviceMain` end to end: root channel, worker spawn, host-call proxy and the IPC hello.
* **Prism UI catches up with upstream 0.1.3.** The vendored kit was at `260f53f1e`, which already had seven of the thirteen later commits; the remaining four files are taken with their package imports rewritten: typography span emphasis, the long trailing value fix, the menu label width, and the collapsible-section header caption/leading gap. Files with local patches are untouched, and the manifest hashes and provenance doc are updated.
* **The dashboard rebuilds on real changes, not on every traffic tick.** The page and the outbound-mode card watch a primitives-only layout record instead of the dashboard map (replaced every second); the restart hint restarts its timer on a second config change; the speed tile shows `--` when no sample has arrived.

**Fixes**

* **The connections list stopped printing a connection's whole volume as its per-second rate.** The clash-api lists each connection with its *cumulative* `upload`/`download` (mihomo's shape), and the host mapped those straight into the wire's rate fields, so every row read `1.2 MB · 1.2 MB/s`: the second number was the first. The two are now sampled apart — the wire's `upload`/`download` are diffs against the previous 1.5 s sample, `uploadTotal`/`downloadTotal` keep the cumulative values — and a connection the core stops reporting is kept with `closedAt` stamped (bounded ring, survives closing the page), so the Active / Closed / All filters and the Closed label mean what they say instead of Closed being permanently empty.
* **The dashboard speed card keeps updating while the window is unfocused.** The lifecycle gate treated `inactive` — visible but without window focus: split screen, the notification shade, a system dialog — as background, so the traffic rebuilds were held and the card froze the moment another window took focus. Only a hidden app (`paused`/`hidden`/`detached`) suspends them now, matching FlClash's live dashboard, and a unit test pins the predicate.
* **One readiness answer for the kernel.** The driver described itself with four independent flags (starting, stopping, recovering, instance-lost) that the status text, the start guard and the diagnostics each combined on their own. `KernelPhase` — idle / starting / running / stopping / lost / recovering — is derived in one place, shown in the speed card's long-press panel, and pinned by tests that walk idle → starting → running → idle and loss → recovering → running. `starting` and `stopping` are now one value instead of a pair, so they cannot disagree.
* **The start path names what it waits for, and stops conflating "no answer" with "refused".** The service engine's boot is a phase of its own (`KernelPhase.engineStarting`) instead of an anonymous "not connected" window, and the host reports whether a start created the engine or joined a prewarm — a prewarm that finished first used to leave the tap without the start command, because the host sampled "is it running" before creating. A start the kernel never answered keeps the button optimistic (the heartbeat recovery converges it); an explicit refusal still rolls back. The run-time cell reads the kernel's own elapsed time, so a clock jump cannot make it jump or go negative.
* **The network-speed card stops showing a false 0 B/s.** The rate event was gated on the core's `trafficAvailable` flag; a snapshot that never set it (a stale kernel build, or a read that raced the box) suppressed every sample, so the card read 0 for the whole session while the tunnel carried traffic. The rate is now derived from the cumulative `uplinkTotal`/`downlinkTotal` over the elapsed time (the per-call deltas can be consumed by any other `Status()` reader) and a snapshot with rate keys always publishes; an idle tunnel still reads real zeros, and the card shows `--` until the first sample. A unit test pins both the flag-independent sample and the totals-derived rate.
* **Smaller fixes:** the update-interval dialog disposes its controller after the exit animation, the connectivity card reads its injectable provider, and dead channel arms are gone (`apps.rescan`, `apps.permission`, the `serviceStatus` capability, `BboxBridge.isRunning`).
* **The start button no longer freezes on repeated stop/start.** `StatusPanel._toggle` left its `_busy` flag set when a lifecycle op threw or never returned, so the card's toggle stayed disabled for the rest of the session. The call now runs in `try/finally` with a 20 s timeout and reports the failure. The toggle itself follows FlClash's start button: a 600 ms hold absorbs a burst of taps, the play/pause/wifi/connecting icons cross-fade and scale instead of cutting, a connecting spinner replaces the glyph, and the shape morph uses `easeInOutCubic` rather than an overshooting curve.

**Removed**

* **The route test is removed.** The Tools entry, its page, `ActionMethod.routeTest`, the `box_api` wrapper and the Go handler (`core/mobile/route_test_actions.go`) are gone; the pinned core's `Instance.TestRoute` stays unused, and the action contract audit counts 22 requests again.
#### 4.13.0

* **Toolchain moves to Flutter 3.50.0, AGP 8.13.2 / Gradle 8.14.7, Kotlin 2.4.21 / KSP 2.3.14.** CI pins the new SDK versions and the local worktree uses a 3.50 checkout; `ffi` 2.2.0 follows the Dart 3.14 resolution, while `material_color_utilities` stays at the Flutter SDK's pinned 0.13.0. `scan_aar_apis.py` moves its stdlib baseline to 2.4.21.
* **targetSdk 36.** Android 16 behavior is now the default (edge-to-edge, predictive back, notification/tile), while compileSdk stays 37 for the Flutter AAR and OkHttp's API-37 TLS types. The native libraries were already 16 KB page-size aligned (verified against the v4.12.1 arm64 APK), so no gomobile link change was needed.

#### 4.12.2

* **The system proxy switch follows the service mode, not the API level.** The capability manifest only knows Android 10+, while the host can write the system proxy only in VPN mode; the inbound page now gates the section on `dashboard.systemProxyAvailable`, so proxy-only mode no longer shows a switch that answers `unsupported`. A widget test covers both values.
* **Toolbox colours are readable in both themes.** Each Bettbox seed is resolved to HCT tone 40 in light and tone 80 in dark (the raw orange was 2.64:1 on white and burnt orange 3.82:1 on the dark surface). Focus now reaches the icon through the card's press surface, hover lights the home cards again, and a press still paints no row wash or shadow.
* **Logs lose the dead label-to-keyword path and the wrong clear target.** No label was ever wired to `onLabel`, so the keyword strip was always empty; the dead path is removed and the level action remains the only chip-era control. The clear button is disabled on the previous-session archive (it used to clear live logcat while showing the archive), and the Chinese labels remain 应用 / 清除应用日志.
* **The speed card no longer blames the core for a failed test.** A timeout with no resolved server now shows `—` instead of “Core stopped”; the stopped wording is reserved for a stopped core.
* **Interaction and robustness fixes.** The TV long-press key handler is removed on dispose/menu close (it could swallow a key for the rest of the process), the terminal editor latches its back action to avoid double confirmation/double pop, `openContainer` checks mounted after its route returns, the dock guards its focus-highlight setState, `sheetNavigatorOf` is null-safe, the paged sheet's first-page pop goes through `onExit`, and the test panel ignores malformed speed samples. Full suite: 673 tests, `flutter analyze --fatal-infos` clean.

#### 4.12.1

* **A toolbox row lights its icon in the tool's own colour.** Following Bettbox's toolbox, every tool and settings entry owns one palette colour (blue, purple, teal, orange, green, pink…); pressing or hovering tints only the leading glyph with it — no row wash, no shadow and no separator change — and the colour holds until the finger lifts, even when the drag starts a scroll. Other list rows keep their usual press.
* **The speed sheet follows the core while it is open.** The outbound card read `box.running` once when the page loaded, so a sheet opened before the service finished starting kept printing "Core stopped" for the rest of the visit; it now watches the box state. A running core whose snapshot names no route shows a dash instead of the stopped text.
* **The log screen's recording level is a setting, not a chip.** The "Recording level <level>" chip is gone; the filter action still opens the level sheet, and both tails keep recording at it. The Android segment, source badge and clear action now read "应用" in Chinese.
* **The Appearance page no longer offers a font picker.** The Font family entry is hidden; an existing font preference still applies, and a new install uses the default font. The full suite (663 tests) and `flutter analyze --fatal-infos` pass.

#### 4.12.0

* **The vendored UI kit catches up with prism_ui main (7 commits, `5d8ed7ab` → `260f53f1`).** The status palette stops filling success/warning containers with a vivid slab: their chroma is clamped to 16, and `onSuccess` / `onWarning` content colors join the scheme, so dashboard chips, records and banners read evenly. `ListHeader` can carry a `caption` under its title, alert routes can grow from an origin they choose (`AlertMotionRouteMixin.scaleOrigin`), and a nested sheet closes when its first page pops (`PagedSheetRoute.onPopFirst`) while popups anchor through `sheetNavigatorOf` instead of the root navigator. `PrismListView` / `SuperSliverList` gain the opt-in `anchorAtEnd` — a list keeps its end in place only where it asks to — with precision fixes, and reversed page/sheet lists open at their readable top (`initialPixelsFromTop`). `showSnapSheet` and `SnapSheetRoute` no longer take `initialScrollOffset`; no caller used it.
* **The fork's own patches survive the sync.** `dialog.dart`'s `_fieldHost()` pane keeps alert fields on a transparent Material, and the two `rendering.dart` imports stay because this SDK does not re-export `ScrollCacheExtent` through `widgets.dart` (the upstream commit that drops them fails analyze otherwise). Upstream's `popup_test` and `prism_list_test` come along on the existing `TestApp` / `HostScaffold` harness: 86 cases, full suite 658 green, `flutter analyze --fatal-infos` clean.
* **The kernel pin moves to `48273be2` (2026-11-15, 47 upstream commits; the sing-box fork follows to `…20261115143940-183cf759ed90`).** Upstream rebuilt the probe environment on `core/internal/testenv` and the main Xray instance on `internal/xray.Stack`, added route-tester and service-check entry points, multi-DNS support and new `TestRequest` fields. The overlay's `test.go` is rebuilt on the new upstream file with the fork's FFI `TestCurrent` fix re-applied (a nil instance resolves to the live box registered by `throne_Mobile_newInstance`), and `bridge_runtime.go` follows the exported `Env.Box` / `Tags` / `Close()` and `probe.BatchIPTest`'s new provider argument. Verified with Go 1.27 + NDK 28 `GOOS=android GOARCH=arm64 go build ./mobile` (exit 0), `go vet ./mobile`, and `core_patch_audit` against the patched checkout; the new upstream route-tester/service-check APIs are not wired into the UI yet.

#### 4.11.2

* **The form confirmation button is whole and unobscured on every settings page.** It no longer carries the filled accent style that left a clipped arc at the neighbouring button group's edge; it stays an independent plain button outside `TonalButtonGroup` and outside `BarItemPresence`'s overlay materialization, so no glass layer can paint over it. Geometry is pinned disjoint from any group.
* **Node editor choice rows survive long values.** An Xray VLESS `settings.encryption` such as `mlkem768x25519plus.native.0rtt...` no longer squeezes its label into a vertical column: the value is width-capped and ellipsized, and a value outside the option list is offered as a selectable current option instead of being silently replaceable by `none`.
* **Proxies buttons and layout.** The bottom-right latency button gains `ElasticPress` motion, the node card's latency/test area becomes a shaped `PressRegion` with a press overlay, and the grid reserves bottom space so the floating button cannot cover the last row.

#### 4.11.1

* **The form confirmation button is a real primary action now.** `Scaffold.confirmationAction` was folded into `TonalButtonGroup` like any other icon, so on a phone "Save" and an unrelated icon were clipped into two halves of one capsule — the shape of a segmented control on the button that commits the whole form. The confirmation is now kept out of the group and rendered last as an independent filled button (solid accent, `onPrimary` glyph), matching the "filled default" the API always documented. Shared fix, so every form page (route/profile/rule editors, settings, node editor, …) reads correctly.
* **One release path instead of three.** `release.yml` now has only `workflow_run`: a successful `main` CI run publishes the stable `vX.Y.Z` for `VERSION_NAME`, with 3 ABI APKs, `SHA256SUMS` and `throne-update.json`, and marks it `releases/latest`. `workflow_dispatch`, `push.tags` and the preview channel are gone; an existing tag is a safe skip, so the next release is cut by bumping `VERSION_NAME`. `docs/github-workflow.md`, `release-runbook.md`, `README.md`, `CONTRIBUTING.md` and the governance spec are synced.
* **Egress IP and speed test work across the FFI/gobind split.** The seeded Default route profile now defaults to `proxy` (with a one-time migration and a startup hook), so the status card shows the proxy exit instead of the device's direct address; a connected session without a mixed inbound no longer falls back to the direct client or serves a stale exit IP. The speed test's two entry points are both fixed: the C ABI export resolves the live FFI box through `currentInstance()`, and the gobind `Mobile.startSpeedTest` path (the one Kotlin actually calls) now resolves a nil `current` through the same fallback in `core-patch/test.go`. The speed page surfaces `rows[].error` instead of a generic "Cancelled"/"instance is not running".
* **The gauge sweep turns steadily and the two curves are distinguishable.** `SpeedGauge` owns a linear repeating controller for its connecting sweep, so it no longer jumps between irregular kernel samples; download/upload curves use primary and its HCT complement (blue / orange on the default theme) with the same pair on both legends.

#### 4.11.0

* **The route data plane belongs to the kernel now: Go is its only writer (ADR 0002, phase 3c).** `route_store.go` + `route_actions.go` keep `route_profiles.json`, `route_rules.json` and `global_route_rules.json` under `<filesDir>/documents`, with atomic writes (temp file, fsync, rename), a version guard, and a mutex serialising every read-modify-write — two concurrent saves racing on one document is exactly the lost update that lock prevents. `basePath` comes from `CoreRuntime.setup` (`app.filesDir`), which Setup mkdir's, so the kernel never asks the platform for a path
* **The whole routing domain moved, not a subset.** 13 actions: profile list / seed / save / delete / set-current, rule list / save / batch-add / reset, and the global pool (get / save / per-profile disable / delete). Behaviour is ported value for value from `BboxRoutes.kt` and `RouteProfile.appendSimpleAddressRule`: the `prefix:value -> outbound` text format (last `->` wins, absent arrow means direct), the lowercase-for-host-but-not-regex rule, one-value dedupe, save folding a (prefix, outbound) pair into one rule while batch-add makes one rule per line, the Default profile's single hijack-dns rule, and the raw-profile read-only refusal
* **Kotlin keeps a read-only view, because `ConfigGenerator` needs a synchronous answer.** `RouteJsonStore` lost every write method (191 lines deleted); `RouteManager.save` / `delete` now fail loudly when the documents exist instead of writing Room behind the kernel's back. `RoomToJsonMigration.seed(dir)` is the one-time hand-over: it copies the three route tables by column name, runs only when the documents are absent, and never syncs back
* **Compatibility with older builds is dropped, deliberately.** `RoutesApi` has no channel arm left: without the FFI driver there is no route store to answer from, and it says so instead of falling back. `BboxRoutes.kt` is deleted down to nothing (`presets`/`addPreset` had no caller either); what remains on the channel is `routes.ruleSets`, which searches the local rule-set catalog
* **`action_contract.py` now scans the whole core patch**, not just `action.go`, and only counts constants declared as `Method` — the wider scan first pulled in `speedTestPhaseLatency = "latency"` and friends and reported them as drift. `schema_audit.py` compares the Kotlin seed against the tables the Go store actually names, since only the route tables moved
* **Tests follow the change.** Ten JVM tests pin the read-only view (every column maps, rules stay ordered and scoped, a corrupt document reads as absent so Room stays authoritative). `routes_page_test` and `input_keyboard_test` drive the screens through a `FakeRouteKernel` attached with `kernel.debugAttach` — the same seam the hand-over tests use — instead of a mock channel
* **Profiles and groups went to Room instead of JSON documents (ADR 0002, phase 3d).** The eight `profiles.*` actions had been writing `profiles.json` / `groups.json`, which nothing read: `GroupRepo` and `ProfileManager` are Room-backed, so a name or order edit answered the old value on the next read. Mounting the documents as a read view cannot fix that while Kotlin keeps writing Room — the readers would answer stale data the moment the other side saved — so both sides now share one database. The kernel opens `databases/sager_net.db` over WAL, which is the journal mode `SagerDatabase` already sets, so short-lived external writers coexist with Room's connection
* **The kernel writes Room through a vendored SQLite, not through Android.** Room has no JNI handle to hand out and the kernel is its own process, so `room_db.go` compiles the SQLite amalgamation into the gomobile `.so` via cgo: one connection per call, `busy_timeout` for WAL writer contention, `sqlite3_get_table` for reads (the row shape the document readers already used). No runtime shared library, no Go module change. The vendored copy is unmodified upstream 3.54.1 — upgrading it means dropping in a newer release, never patching the 9 MB file
* **`GroupRepo` and `ProfileManager` lost their JSON fallbacks back to plain Room.** They had grown guards that refused to write while a document existed; with Room the single authority those are gone, which is what makes a rename, a reorder and a node delete actually reachable. `data.refresh` stays: Room's invalidation tracker does not observe writes from outside Room, so Dart asks the host to re-read the catalog after each kernel mutation
* **`profiles.reorder` reproduces `setDisplayOrder` exactly.** The rows in the request become `0..n-1`; ids naming no group are dropped, duplicates count once, and groups the caller omitted follow in their stored order. Renumbering only the named rows would interleave them with the ones left behind — the ordering rule is a Go function with tests, not SQL inline
* **The dead JSON-profile code is gone**: `ProfileJsonStore`, `GroupJsonStore`, `profile_store.go`'s document store, and their tests. `RoomToJsonMigration` now seeds only the three route tables, because profiles and groups never need a document

#### 4.10.0

* **The 16 `routes.*` handlers leave the bridge's 136-arm `when` for a registry (ADR 0002, phase 3b-2).** `BboxActions` keys handlers by the same dotted names and the bridge now forwards once (`BboxActions.invoke`) before falling through for everything else. Returning `Unhandled` rather than throwing is what makes the migration incremental: a domain moves while every other name keeps its existing arm, and a name added to one table cannot break the other
* **Argument coercion is normalised in one place.** The platform codec hands numbers over as `Int`, `Long` or `Double` depending on the device, so `as Long` is the kind of cast that only fails on some hardware; `requireLong` / `requireString` / `ruleList` / `idList` do it once. `routes.ruleSets` keeps its `RouteManager.catalog()` + search body but now lives in the registry too
* **`channel_audit.py` reads both tables.** Its `kotlin_handlers()` only scanned the bridge's `when`, so a moved domain would have looked like a missing handler and failed CI for the wrong reason. `registry_handlers()` parses `register("…")` from `BboxActions`, and the audit unions the two — the count stayed at 136, which is the check that nothing was dropped in the move
* **Not moved to Go yet, deliberately.** `routes.*` still resolves through `RouteManager`, which now prefers the JSON documents (phase 3b-1). Pushing the handlers into the Go dispatcher needs Go to read those same files, and two writers on one document set is a worse failure mode than one Kotlin implementation. The registry is the seam that makes that move a swap rather than a rewrite

#### 4.9.0

* **The first data plane moves onto JSON documents: route profiles and rules (ADR 0002, phase 3b).** `RouteJsonStore` keeps `route_profiles` / `route_rules` as two atomic JSON documents beside the database. It speaks the same row shape as Room — `RouteProfileEntity.of` / `toModel` and `RouteRuleEntity.of` / `toModel` are reused unchanged — so ids, rule order, JSON blobs, booleans and nulls round-trip without a hand-written field mapper. Writes are temp-file + rename
* **`RouteManager` switches at runtime, and Room stays authoritative until the documents parse.** Only `load` / `get` / `save` / `delete` / `ensureDefault` / `isUsable` gained a branch; every other method and every caller (`BboxRoutes`, `ConfigGenerator`, the group route picker) is untouched. `RouteJsonStore.ready` is false when no document exists, and any read failure answers null, so a missing or corrupt file falls straight back to Room — the switch cannot lose a user's routes, only skip itself
* **`ready` treats either document as established.** Requiring both files would leave `save()` on Room right after the first profile was written to JSON, splitting the two stores — the exact divergence the switch exists to prevent. A profile set with no rules is a legitimate state (a fresh Default profile)
* **Diagnostics are injectable.** `RouteJsonStore.logger` defaults to `Logs.w` but the corrupt-file path is exercised by a JVM test, where `android.util.Log` is unmocked; the test swaps the sink instead of the production code avoiding its own logging
* **Ten JVM tests pin the round-trip**: every profile and rule field survives, rules stay ordered and profile-scoped, ids increase, update reports a miss, delete takes the rules with it, a corrupt document reads as absent (so Room stays authoritative), and `isUsable` follows the raw flag

#### 4.8.0

* **The speed test is the first data-plane domain on the action bus (ADR 0002, phase 3a).** Four actions — `startSpeedTest`, `cancelSpeedTest`, `speedTestServers`, `speedTestOutbounds` — are registered in the Go dispatcher and mirror the typed calls' wire payloads exactly, so the screen does not branch. With the FFI driver up, `SpeedTestApi` goes through `ThroneKernel.invoke`; the gobind/channel path stays for the service-owned core, which has no Dart FFI instance
* **Progress is pushed, not polled.** `StartBettboxSpeedTest`'s 200 ms push callback now also posts `{"method":"speedTest","data":…}` to the Dart message port, so the screen subscribes to `ThroneKernel.speedTestStates` instead of issuing a `speedTest.query` every 250 ms. `lastSpeedTestState` lets a screen opened mid-run paint immediately. The Kotlin-side snapshot is untouched, so the typed callers keep working
* **A run's end is decided by the kernel, not inferred.** `phase == "done"` or a non-empty `error` finishes the run; `cancelled` stops following but is deliberately not written to history. The polling path is kept for the service-owned core, and both paths share one `_finishSession`
* **Eight unit tests pin the frame contract** — a push is never mistaken for an action result (no id, no code, so `ActionResult.decode` returns null), non-`speedTest` events are ignored, a non-map `data` is dropped, and the four termination cases (done / error / in-flight / cancelled) are distinguished

#### 4.7.0

* **The data plane has a file/JSON source (ADR 0002, phase 2).** `flutter/lib/data/document_store.dart` keeps seven versioned documents — the seven Room v20 tables — under an app-private `documents/` directory, with atomic writes (temp file + rename), a version guard that refuses newer shapes, and read paths that return null rather than throwing on corrupt files. Bettbox's `SpeedTestStore` pattern, without a new dependency
* **Room -> JSON migration is a raw table dump, not a field map.** `RoomToJsonMigration.kt` exports every column of every row by column name into `data.documents`, so ids, JSON blobs and nulls survive verbatim and no field can be silently dropped. Room is never written or deleted, the export is read-only and idempotent, and Dart only treats the snapshot as authoritative once all seven documents parse. The startup call sequence is deliberately unchanged: `ensureDocumentStore()` is opt-in, so phase 3 can switch each domain over one at a time
* **`schema_audit.py` now guards the migration's table list three ways** — Room's exported v20 schema, the Kotlin migration's `val tables`, and the Dart `documentNames`. A missing table is a CI failure before it can become a user's vanished profiles. Thirteen unit tests pin the envelope round-trip, the foreign-version refusal, null preservation, atomic replacement (no temp debris), corrupt-file tolerance and the all-seven `initialized()` gate

#### 4.6.0

* **The kernel has a Bettbox-style JSON action bus (ADR 0002, phase 1).** One new C export `throne_invoke_action` unmarshals `Action{id,method,data}`, dispatches through a Go registry and posts `ActionResult{id,data,code}` to a reply port. Dart's `ThroneKernel.invoke<T>` mints an id, registers a `Completer` and demuxes replies on one long-lived `ReceivePort`; a timeout removes the pending entry so a late reply cannot complete a dead Future. `ActionResult` errors become `ActionException`, and push events (`{"method","data"}` with no id) stay on the existing broadcast stream
* **The 424 typed `throne_*` exports are kept as the handlers' implementation.** This is an additive entry point, not a rewrite: `symbol_audit.py` still reports 425 = 425 = 425 across Go exports, both `bridge_symbols.h` copies and Dart lookups. The declaration and the runtime body are also in `tools/bindgen/bindgen.py`'s `EXTRA_EXPORTS` / `emit_go_runtime` templates, so regenerating does not drop them
* **`action_contract.py` is now a hard gate.** With the protocol files present it checks Go `Method` constants ↔ dispatcher registry ↔ Dart `ActionMethod` by wire string; the push-only `message` tag is excluded. Nine unit tests pin the wire encoding, result-vs-push distinction, error codes and malformed input
* **Verified end to end locally:** rebuilt `ThroneCore.aar` (95 MB, three ABIs) with `throne_invoke_action` present in `libthrone.so`; `flutter analyze` clean, 458 tests pass, all ten diagnostics green

#### 4.5.0

* **ADR 0002 replaces the conservative FFI boundary with a phased Bettbox alignment.** ADR 0001 had settled on Kotlin owning the data plane, the typed `throne_*` ABI staying, and no JSON action bus. The user asked for the whole project — kernel architecture included — to be aligned with Bettbox, so 0001 is marked superseded (kept as history) and 0002 records the target: one `invokeAction` C entry point with `Action{id,method,data}` / `ActionResult{id,data,code}`, `id → Completer` correlation, file/JSON storage replacing Room as the data-plane source, and progress pushed from Go instead of polled. The transport layer (message port, long-lived isolate, `NativeApi.initializeApiDLData`) was already Bettbox-shaped and is kept. Phases 0-3 land in separate PRs; Riverpod and the dual Flutter engine are deferred
* **`tools/diagnostics/action_contract.py` gates the new bus before it exists.** It checks that Go `Method` constants, the dispatcher registry and the Dart `ActionMethod` enum agree by wire string — the exact drift Bettbox itself has (`resetConnectionsMethod` vs `resetConnections`, 72 vs 74 methods). It reports "not established" and passes during phase 0, then becomes a hard gate once the protocol files land. Wired into `ci.yml` alongside `symbol_audit.py`; the three-way typed-ABI equality and the channel audit remain in force

#### 4.4.0

* **The speed test is Bettbox's screen, with Bettbox's feature surface.** The page now carries the pieces it was missing: an outbound card that names the exit node, the route the test's own connection took, and the provider's server on three rows (tap opens the pin picker); a settings dialog holding the provider, transport, duration, connection count and the pinned server; a history sheet with the 14-day / 200-record window, a per-run detail view and a clear action; and a run summary row that opens that dialog. A finished run is recorded automatically — a cancelled one is not, since it measured nothing
* **The kernel reports the route, not just a label.** This kernel is sing-box, not mihomo, so Bettbox's `statistic` tracker does not exist here; what does exist is the outbound group list, and a group's selected tag *is* the node the test dialled. `SpeedTestState.route` now carries that group path (outermost group → node), a `direct` flag, and room for a rule name, so the card can print "Proxy › TOKYO" instead of a bare tag. The old flat `outbound` string stays for callers that only want a label. The walk is cycle-guarded, so a group that selects itself cannot spin
* **History has its own rules, tested without a controller.** `pruneSpeedTestRecords` is pure: the retention window is inclusive at the boundary, the 200-record cap applies after sorting so an old burst cannot evict a fresh result, and the append path writes the pruned list back in one replace. Ten unit tests pin those rules plus the record's JSON round-trip and the "missing keys default instead of throwing" case
* **Rows that lie about the core are gone.** With the core stopped the card says so rather than inventing `DIRECT`, and the disclosure chevron only appears when a pin can actually be honoured

#### 4.3.2

* **Run time and city follow the reference layout.** The pair keeps the clock in a narrow column and lets the city take the rest, one label-height apart, instead of an even split with a gap that read as two unrelated columns. Run time holds a floor wide enough for `HH:MM:SS` at the app's largest text scale, so a long uptime or a 1.4 scale no longer ellipsises the clock; a layout test pins that width at 1.4

#### 4.3.1

* **A refused speed-test endpoint is reported as refused.** The load workers' errors were counted and thrown away, so a provider answering 403/429 on `/download` read as "unavailable" — the exact mislabel the previous round set out to remove — and an upload-only run whose every attempt was refused finished as a successful test that transferred nothing. The workers now keep their errors and the direction returns a refusal verdict. Zero latency samples also keep the last error, so `timeout` is reachable instead of every dead endpoint reading as unavailable
* **A group delay test animates per node again.** The batch marks every id of the group in one set so the action can be awaited once, and the card read that set as "this node is running" — so every node spun for the whole batch and the session's queued/testing rows were unreachable. A group run now defers to those rows: the node under test spins, the ones still waiting show the clock
* **Provider fallback has its own flag.** It shared `Fallback` with the transport downgrade, whose write ran later and erased it, so a successful h2/h3 run dropped the "Fell back" note while still naming the substitute provider
* **The rule list's drag order matches what you see.** The pool's reorder handler subtracted one from the drop index a second time; `onReorderItem` already accounts for the removed row, so every downward drag persisted one slot short
* **The per-configuration opt-out is reachable again.** Deleting the profile screens removed the only switch that turned a pool rule off for one configuration; the rule sheet now offers it, so a configuration that had a rule off can change its mind
* **The run-time clock keeps its width.** The row's gap shrank but the flex swap gave the clock the narrower column, so `HH:MM:SS` ellipsised at large text scales
* **Smaller fixes:** the gauge reuses `drive(CurveTween(...))` instead of leaking a `CurvedAnimation` per sample; the per-profile rule screen has an entry from the Routing menu instead of being orphaned; the gauge row's glyph key is the enum's own spelling, so the tests that name it actually match

#### 4.3.0

* **The speed test falls back to another provider instead of giving up.** When the chosen provider's discovery endpoint is unreachable from the exit (Apple's mensura CDN, Cloudflare's trace and speedtest.net's server list sit behind different networks), the run now tries the siblings before reporting `unavailable`, and the card says which provider actually ran and that it fell back. A provider the picker names is a preference, not a requirement — every one of them measures the same hop
* **The gauge's arc moves continuously.** The needle chased each 200 ms sample through a `TweenAnimationBuilder`, which restarts its tween from the current value on every rebuild, so with a 450 ms chase it never finished a segment and the blue arc stuttered. It now runs on its own controller and is simply retargeted, one ease into the next
* **A single node's delay test spins again.** The card read the shared session row only when the row's `startedAt` was >= this process's request time — two clocks that need not agree — so a group run could never show its rows, and the `!individualTest` guard that replaced it kept a finished one-node run spinning. The row is now read while a group action is in flight, and a node tap owns its card until `groups.test` returns
* **The Routing page is the rule list, with nothing around it.** Route profiles are gone (`RouteProfilesPage`, `RouteOverridePage` and their Dart API), so the shared pool *is* the default route for every configuration; the section title went too, and so did WARP's entry. What is left below the list is the switches that decide how rules resolve and mirror, one tap deep
* **The routing rule rows are rounded like every other list.** `DecorationListItem` derives its corners from `ItemPositionProvider`, and a `ReorderableListView` never provided one, so the pool's rows came out square while every other card on every other page was rounded
* **The status card's run time and city sit close together** — an 8 dp gap and a rebalanced split instead of a 16 dp hole in the middle of one summary line

#### 4.2.0

* **The speed test stops calling everything "blocked".** `blocked` used to be the fallback for every "the run measured nothing" branch: no latency sample, zero download throughput, an empty speedtest.net server list, a Cloudflare trace without `cf-ray`, an Apple config that omitted the URL of a direction this run was not even testing. A provider that merely timed out therefore reported "The test endpoint is blocked" and sent users hunting a firewall that was never there. `blocked` now means one thing — the provider answered with a status that refuses the request — and the no-data branches report `timeout`/`unavailable` from the real request error. The Apple config is validated per direction, the Cloudflare target only needs the exit IP from its trace, and a speedtest.net list that answered but had no reachable candidate reads as unavailable
* **A single node's delay test animates like a batch run's.** The card's `FadeBox` child carried a constant key, so tapping one node swapped bolt → spinner → delay inside a single key and the cross-fade never ran, while a batched run — whose rows change keys as the queue advances — animated. The key now names the phase, so the one-node tap fades exactly as FlClash's does
* **Routing is the global added-rules pool, and nothing else.** The page had grown five stacked sections around the one thing it exists for: the pool was a sub-page, and the profiles entry, two domain strategies, the rule-set mirror, ad blocking, the auto-update pair and WARP all sat below it. The pool now fills the page — inline list, drag order, add, import, multi-select delete — and every other control moved into the ⋮ menu as "Route profiles", "WARP", "Route settings", "Automatic updates" and "Restore defaults". The pool body itself is shared (`GlobalRulesBody` + `GlobalRulesController`), so the standalone Global rules page still works where something opens it
* **Inbound, Node presets and Subscriptions moved under "Advanced settings".** They are configuration surfaces touched once and rarely revisited, and sitting between Appearance and Testing made the common entries harder to scan. One "Advanced settings" row on the settings list now holds the three of them

#### 4.1.0

* **The speed test runs inside the kernel and follows Bettbox.** `core/mobile/speedtest.go` (patched in by `buildScript/core-patch`) runs Bettbox's tester over the instance's own outbounds: Apple mensura, Cloudflare and speedtest.net, h1/h2/h3 transports, N parallel streams for a fixed duration, 20 latency samples with jitter, download/upload loaded latency, RPM, the exit IP and the per-sample curves. Four gobind calls sit behind the existing channel, so the C ABI above them is unchanged and the test measures exactly the hop the selected outbound names
* **Speed animation is one set of widgets.** The speed screen and the test panel draw the same gauge, phase row and curve, so a single run and a batch run move alike. The screen also gains Bettbox's provider, protocol, duration and stream count pickers
* **Rules have their own screen.** The profile form no longer folds the rule list inside itself: `additional_rules.dart` lists every route profile's rules with a search field, drag order, an import button, an add button, an empty state, and a per-row edit/delete menu. The profile editor keeps a row that opens it, and the JSON fragment import an earlier simplification dropped is back
* **The proxy-chain picker no longer throws.** Material's `CheckboxListTile` wants a `Material` ancestor the dialog frame does not provide, so every open failed with `Null check operator used on a null value` over a blank dialog; Prism's own checkbox row replaces it. The picker also skips selectors and chains, which a hop may not be
* **A rule row's corners follow the section's real rows.** The last rule no longer rounds its bottom against the "Add rule" row beneath it
* **Delay testing follows FlClash's target rules.** Targets are deduped, the rows FlClash refuses to test (REJECT, REJECT-DROP, PASS, REMATCH) are skipped, and one group's run no longer overlaps another's

#### 4.0.1

* **Proxy latency results now update the active card in place.** The proxy page watches catalog state, so the freshly persisted delay replaces the spinner without selecting another node. Single-node tests keep their own running state instead of inheriting a shared test-session queue, and the hit target shrinks to the delay figure so the rest of the card only changes the selected node.

#### 4.0.0

* **The platform line moves to compileSdk 37 and current dependency majors.** OkHttp is now 5.5.1, ZXingLite 3.5.0, rosemoe editor 0.24.7 without a Kotlin stdlib exclusion, and ThroneCore follows `5e753ce7`; targetSdk remains 35 pending a separate platform behavior review

#### 3.3.2

The 3.3.2 stable maintenance release. Physical arm64/TV regression is optional and tracked separately in Issue #17.

* **The 3.3.2 maintenance pass hardens imports, scanning and kernel recovery.** A subscription corpus now covers standard, MIME-wrapped and URL-safe Base64 plus JSON bodies; the import scanner is split out for reuse; QR scanning runs in a host ZXing activity and removes the mobile_scanner/ML Kit payload; profile wire encoding and the kernel heartbeat policy are independently testable; protocol, group and auto-selector pages gain render regressions; coverage gates now measure owned code rather than generated FFI/vendored UI; and the roadmap reflects the current release line
* **GitHub delivery now skips redundant work.** ThroneCore restores its AAR cache before cloning the pinned core; docs-only changes take a lightweight CI path; automatic previews skip commits with no app or build-input changes since the latest release tag; CI artifacts upload only on `main` or failure; and the governance audit runs weekly instead of daily
* **Speed tiles and delay tests follow FlClash.** The dashboard keeps FlClash's 1.45 tile ratio with the traffic chart filling the area under the title. Queued proxies show a clock, the running group shows a spinner, finished nodes show their delay, and Test all runs as a visible queue in both grid and list layouts
* **Rule JSON import uses the same multiline dialog as rule fields.** The import flow opens in the same title/description/text-field/action layout as the IP CIDR editor, while retaining schema parsing and the route/DNS preview
* **The Kotlin bridge namespace is now `io.flrone`.** Core, model, bridge, Flutter host, manifest, ProGuard rules, tests, JNI names, audit scripts and live docs moved from `io.throne.bbox`; the existing `io.flrone/box` MethodChannel is unchanged
* **DNS rule import has a dialog regression test.** The test enters the JSON in the same dialog field and taps its actual Import action instead of bypassing the UI path
* **Rule and proxy interactions are tightened.** JSON import now uses the same multiline dialog as the rule fields; the node speed-test panel hides IP check, test kind and scope; clicking a node delay shows a visible running spinner until the test finishes; and upload/download charts use distinct colors
* **The follow-up FlClash and Throne parity round lands.** The speed panel keeps both upload (tertiary) and download (primary) curves after a test finishes; proxy cards consume the live test session so queued nodes show clocks and only the active node spins while `groups.test` stays pending for the whole run. Outbound IP details use the newest of the IP and quality timestamps, JSON import classifies route and DNS rules without a kind picker, and Node presets now match Throne for Android's mode-dependent Mux/Xray rows, fragment gating, uTLS choices, TLS-trick scope and combined HTTP/2 plus QUIC section
* **Review cleanup removes the duplicate latency path and closes two edge cases.** Retesting a node now ignores the previous finished session until the new session starts, mixed route/DNS imports validate each rule against the correct schema instead of producing false errors, and the orphaned fire-and-forget test methods are gone so only the awaitable bridge path remains
* **Preview publishing follows successful main CI automatically.** `release.yml` now listens for the completed `CI` workflow, verifies the tested commit is still `main`, skips an already-published tag, and publishes the next `vX.Y.Z-pre.N` GitHub prerelease with the existing signed asset and no `throne-update.json`; stable releases remain manual or tag-driven
* **Proxy delay testing now follows FlClash's target selection.** The group action tests only the rows visible after search/timeout filtering, a node action tests exactly that node, and Test all keeps the full group set while the existing per-row queued/running session animation remains intact
* **Delay tests now measure the live exit instead of trusting a probe.** The running node is tested through the instance already carrying traffic and its result is persisted to the card; probe tests for other nodes issue one request like FlClash, use at least an 8-second floor and migrate the legacy Cloudflare default to `generate_204`. Group and Test all runs measure the live node separately, so a probe-box failure can no longer mark an actually working exit as unreachable
* **Runtime regressions are closed in one pass.** The outbound IP card follows the live core instead of a stale mixed-inbound cache, stamps each answer when it arrives, and shares one routed HTTP path with quality checks; proxy delay tests always clear their spinner with a bounded native session; single-rule enable/disable saves canonical booleans, refreshes the list and reloads the active route; replaced egress clients and detached probe sessions release their dispatchers and connection pools
* **GitHub validation is no longer duplicated.** `ci.yml` runs feature branches only through their pull request and reserves push runs for `main`, so one commit no longer creates both push and pull-request copies of the same build, Flutter tests and audit artifact uploads
* **Preview and stable share one package identity and one release workflow.** Both channels now build with `PACKAGE_NAME` (`com.throneflclash`) and the same release signing key, so a preview can upgrade a stable install in place. `release.yml` handles `channel=preview|stable`; the separate preview workflow is removed while GitHub prereleases, artifact-only builds and the no-manifest preview contract remain intact
* **Verification:** `main@fa3a18db` CI and CodeQL are green, the unified preview build `3.3.2-pre.11` is published, and 424 Flutter tests pass on this follow-up branch. The 3.3.1 physical-device matrix remains tracked in Issue #17; the 3.3.2 baseline was closed in Issue #22

#### 3.3.1

The first stable release since 3.3.0. Previews pre.1-pre.23 were the test bed. CI, release-candidate packaging, signature verification and the x86_64 upgrade check passed; the remaining physical-device regression matrix is tracked in Issue #17.

* **The Dart driver owns the core end to end.** Start, stop and reload are serialized; the running core handle is registered with the host, adopted after a Flutter-engine restart, and closed by the service when the UI is gone. A lost core no longer leaves the start button lying or a second box fighting over the same TUN
* **The data plane moves closer to Room.** Route profiles are read over `dart:ffi` with a transparent channel fallback; the schema gate checks the columns every query names, and closed, invalidated or concurrently used SQLite handles now fail safely instead of reading freed memory
* **The notification becomes configurable.** A dedicated Notification page exposes title and content templates, speed and traffic switches, the service group and the button picker. Templates render `{title}`, `{up}`, `{down}`, direct and total counters, and multi-line content uses BigText; the pre.17 ICU crash is covered by JVM tests and the Kotlin regex audit
* **The IP card is faster and richer.** The quality chain reports each answer as it lands and no longer waits on a silent source; the outbound detail page adds an explicit, on-demand Bettbox-style lookup with merged geography/organisation fields and a bounded fraud-risk bucket
* **Routing tools catch up with Throne.** The rule editor gains the upstream scalar pickers, keeps unknown legacy values rather than dropping them, imports sing-box rule fragments and DNS `dns.rules` fragments, and edits list members one per line. Route summaries and condition tokens follow Throne for Android
* **Memory and startup work use Android's accounting.** Process RSS/PSS and the core's own memory are reported separately, startup builds the config while the service comes up, and the pinned dashboard build is 5.4 MB smaller without the bundled color-emoji font
* **UI and core stay aligned with upstream.** The Prism sync, Throne core 1.4.1 pin, Flrone identifier unification and Bettbox runtime guards from the preview line are included. The in-app updater now points at this repository
* **Release and repository checks are auditable.** The AAR channel surface is measured against a budget, the dashboard is pinned, preview/stable release shapes are validated, and governance checks cover the updater constant, tags, assets and changelog/version agreement
* **Verification:** `flutter analyze --fatal-infos` is clean, 387 Flutter tests pass, both CI jobs are green, and `channel_audit`, `symbol_audit`, `ffi_regression_test`, `settings_audit`, `schema_audit`, `generated_models_check`, `kotlin_regex_audit`, `aar_channel_audit` and `py_syntax_check` pass. The lightweight QR-scanner rewrite (PR #16) is deliberately not part of 3.3.1 until its single-code, multi-frame, denied-permission and back-navigation checks have run on an Android device
* **Verification boundary:** CI, the signed release-candidate build, ABI/SHA-256/signature checks and an x86_64 API 35 upgrade test passed. The arm64/TV matrix in `docs/device-checklist.md` remains tracked in Issue #17 and must be completed immediately after publication; the maintainer explicitly approved this release before those remaining checks were completed

#### 3.3.1-pre.23

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one is the boundary round from the architecture review: a pinned and slimmed dashboard, an audited AAR channel surface, and a core that a Flutter-engine death no longer leaves unowned. No UI change.

* **The dashboard build is pinned and 5.4 MB lighter**: `.github/actions/sing-box-dashboard` used to pull the moving `gh-pages` head on every build — the only upstream that was not pinned. It now downloads `SagerNet/sing-box-dashboard` at `d77c2f016a7681aa1704e9f83c69139edb230c97` (2026-10-11), the same way `THRONE_CORE_REF` pins the core. `buildScript/dashboard_slim.py` then deletes the color-emoji woff2 (5.4 MB, roughly 10% of the APK), strips its `@font-face` and its `sw.js` precache entry, and keeps the CSS `Noto Color Emoji` fallback so the WebView uses the device's own glyphs: 7.9 MB -> 2.5 MB. The script is idempotent and fails the build if a future pinned ref no longer carries the expected font and CSS shapes, rather than silently shipping the full bundle
* **Binary-only channels are audited**: `channel_audit.py` sees method names in source, but `io.flrone/*` channels registered inside a vendored AAR were invisible — exactly the `ghostty` / `openconnect` / `terminal` gap the pre.19 note left open. `tools/diagnostics/aar_channel_audit.py` scans every such string in a given AAR / JAR / APK / DEX and in `flutter/lib` against the budget in `aar_channels.txt`; CI runs it on the Flutter AAR and on every freshly built `ThroneCore.aar`. An unknown name fails the push, so a ref bump that widens that surface cannot land unnoticed
* **An engine death no longer strands the core**: the FFI driver registers the running Instance's numeric handle with the host over `ffi.handle` once a start holds, and clears it on every stop, failed start and dispose. A stop from a widget, tile or notification in ffiMode is answered by a `serviceStop` event while the UI is attached; once `cleanUpFlutterEngine` has run there is no subscriber, so `BaseService.stopRunner` closes the adopted handle through a new `Core.closeInstance` JNI thunk over `throne_Instance_close` instead of leaving the tunnel up until the process dies. `ffi.mode` returns the handle to a new engine, which adopts the still-running core through `KernelWorker.adoptInstance` rather than building a second box on the same tun. `docs/bbox-bridge.md` records the contract, and four new handshake tests pin registration, host stop, adoption and a stale handle
* **Checked**: `flutter analyze --fatal-infos` clean, **387 tests pass**, CI green on both jobs; `channel_audit`, `symbol_audit`, `ffi_regression_test`, `settings_audit`, `schema_audit`, `generated_models_check`, `kotlin_regex_audit`, `aar_channel_audit` and `py_syntax_check` all green; the pinned dashboard slims 7.9 MB -> 2.5 MB and is idempotent
* **Still needs a device**: no Android smoke test ran here. Kill the UI while the VPN is up, stop it from the notification, then reopen the app — the tunnel should close on the stop and, if it was left running, come back without a second box fighting over the tun

#### 3.3.1-pre.22

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one fixes the two things found on pre.21: a row that stood out on the rules screen, and an IP card that held its result back.

* **The batch-add row reads like its neighbours**: `Batch add simple rules` carried the dialog title's style — 20dp emphasized — while the rows around it (Add rule, Reorder rules, Restore default rules) are 17dp list titles, so one row of the rules section stood out bigger and heavier. It is a list title now, and the dialog keeps the title3 style every dialog on these pages uses
* **The IP card shows each quality answer as it lands**: the six-source chain delivered one result at the end, so the type and quality chips sat behind skeleton pills — and on a refresh hid the answer the card already had — until the chain converged. `lookupIpQuality` now reports the answer it would deliver as it arrives: the first inferred one as soon as a source speaks, then the precise one that replaces it. The chips update in place the moment anything is known, and a running lookup refines what is on the card instead of blanking it. The lookup's own outcome is unchanged — the future still completes with the precise answer or the first inferred one, so cache writes, expiry and the failure cooldown read the same record — and a new `ip_quality_test` pins the two-stage report
* **Checked**: `flutter analyze --fatal-infos` clean, **383 tests pass**, CI green on both jobs. On a device: the rules screen's four rows at one size, and the status card's chips appearing as soon as a source answers and staying put through a refresh

#### 3.3.1-pre.21

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one is the font-size fix on the settings rows, and nothing else.

* **A row's value now reads at its label's size.** pre.20's rule editor showed the name field at 17dp and the picker values beside it at 11dp bold — `ListRow` sizes its trailing slot for side marks (caption2 emphasized, the size a chevron wants), while `FormRow` keeps its value in the title slot and `ListItem.options` shows its value through a body-size button. Three conventions shared one page, and the value read as a footnote next to its own label. `context.listValueStyle` is the picker value now — body size, secondary colour — and every hand-built value carries it: the rule editor's type / target / outbound / action / reject-method / strategy rows, the route editor's outbound row, node tuning, auto selector, group settings, profile details, the protocol form's picker rows, the test panel, the memory panel and the egress quality failures. 27 rows across ten files
* **Left as it is**: `ListItem.input` rows (Throne settings, backup) draw their value inside prism's `list_item.dart` at the side style; moving those needs a second drift patch against the vendored copy, so they stay 11dp bold for now
* **Checked**: `flutter analyze --fatal-infos` clean, **382 tests pass** (the parallel backoff flake stayed quiet this round), CI green on both jobs. The acceptance check is visual: install this build, open a saved rule, and the name field and every picker value should read at one size

#### 3.3.1-pre.20

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one closes out pre.19's two loose ends — the IP card reports one source, the rule editor folds Advanced away — and then takes a structural pass over the code the previous previews landed. No behaviour change beyond those two UI decisions.

* **The IP card reports the probe that answered**: the Bettbox-derived enrichment block is gone — `ip_enrichment.dart` (284 lines: three detail sources, the field-wise merge, the scamalytics risk score) and its 195-line test are deleted, and the two parallel source rows collapse into one. The card shows whichever probe actually answered, so an unanswered egress probe can no longer sit next to a confident-looking quality row. The automatic six-source quality path is untouched
* **The rule editor reads as Rule / Match / Advanced**, with Advanced collapsed by default, the ThroneForAndroid shape. Picker dialog titles and option labels share `AppTextStyle`, so every `SimpleDialog` in the page lays its rows out at one size
* **`pages/routes.dart` becomes five files.** It held four pages, the rule-text formatters and the enum tables in 1395 lines — the only page module under `lib/pages/` that was not one page. `route_texts.dart` keeps the tables and the pure formatters (`ruleName`, `outboundToken`, `routeActionColor`, `ruleActionText`, `ruleConditions`, `ruleRowSubtitle`); `route_profiles.dart`, `route_editor.dart`, `rule_order.dart` and `rule_editor.dart` are one page each, carrying the dialog only it opens (`_BatchAddDialog`, `_MultiChoiceDialog`, `_RuleSetDialog`). `widgets.dart` exports the five, so no call site changed
* **`RuleEditorPage.build` is 14 lines instead of 250.** Match and Advanced used to sit four levels inside `children: [if (custom) ...[if (_advancedOpen) ...[`. The rule shape comes from getters now (`_isSimple` / `_isEndpoint` / `_isCustom` / `_simpleKind`), and `build` is a `FormPage` over `_ruleSection()`, `_simpleSections()` and `_customSections()`. Lines indented eight levels or more drop from 83 to 29
* **`ruleConditions`' scalar branch loses a test that could not fail**: `raw?.toString().trim() is String` is true by type, and the same string was trimmed three times. It is a plain if/else now, same output
* **The kernel lifecycle has one attach path and one teardown path**: `initialize` and the tests' `debugAttach` carried the same four subscription lines twice, and a failed start nested eight cleanup statements five levels into a `catch`. Both are `_attach` / `_detach` now and the catch is two lines. Four declarations nothing referenced are gone: `readCString` and the private `_cstrPublic` behind it (the generated bindings carry their own `_cstr`), `configEncoder`, and `dnsStrategies` — the rule editor's enum table is the one source for strategy values
* **Checked**: `flutter analyze --fatal-infos` clean; **382 tests pass** and coverage is 54.69% (floor 40%) on a full run — 15 fewer than pre.19, because the deleted enrichment suite was exactly those 15. A parallel run can trip the backoff test described below, which passes 13/13 with its file alone (three runs). `channel_audit`, `symbol_audit`, `ffi_regression_test` and `generated_models_check` green; neither side of the bridge changed
* **Still needs a device**: no Android smoke test ran here, same as pre.17 and pre.19. Installing this build, starting the VPN, opening a saved rule and folding Advanced back open remains the acceptance check
* **Known, unfixed**: `kernel_handshake_test.dart` is flaky when the suite runs in parallel — `a manual start during the recovery backoff rebuilds, not swallows` depends on real 5/20/80 ms delays. It passes 5/5 alone and failed 2 of 4 full runs, including one on a pages-only change. Replacing `Future.delayed` with a fake clock is the fix, and it is test infrastructure, not this run

#### 3.3.1-pre.19

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one lines the rule editor up with Throne for Android and adds Bettbox-style, on-demand IP detail and risk lookup to the outbound card.

* **Rule conditions become pickers instead of free text**: five fields — `ip_version`, `network`, `protocol`, `reject_method`, `strategy` — are now `SimpleDialog` option rows whose value sets are lifted verbatim from Throne's `arrays.xml`. `ip_version` stores `4`/`6`, not the `ipv4`/`ipv6` hints the text box used to accept; `network` gains `icmp`; `protocol` carries the full upstream set; `reject_method` and `strategy` keep an empty first "unset" option. Throne's `ensureValue` is reproduced: a rule saved with a value the picker does not know (an older `ipv4`, say) has that value appended as a live option rather than dropped, so opening and saving an old rule cannot lose it. Picking the unset option removes the key instead of writing an empty string. `action` gains `hijack-dns`, keeps the existing `bypass`, and uses the same helper
* **Bettbox-style IP detail, on demand**: `common/ip_enrichment.dart` adds a self-contained enrichment layer — three detail sources (`ip-api.com`, `get.geojs.io`, `api.ip.sb`) parsed into a field-wise `merge` that fills gaps without overwriting, plus scamalytics `Fraud Score` parsed into low / medium / high / very-high buckets (clamped to 0..100, HTML comments ignored). It is wired into the **Outbound IP** detail page behind an explicit look-up action: nothing fires on the dashboard's automatic refresh path, so the request-count, URL, wave-timing and pixel-height assertions in `ip_quality_test.dart`, `status_panel_test.dart` and `status_panel_parity_test.dart` are untouched. The automatic quality path stays on its original six-source hedged chain; the Bettbox source list is a switchable, on-demand layer. Source labels pass through as given — Bettbox's Hong Kong / Macao / Taiwan country-code rewriting is deliberately **not** ported
* **Pinned and checked**: pure-function tests lock the rule value sets, `ensureValue`, unset labels, key removal and a legacy `ipv4` render; the enrichment module's tests cover all three detail parsers, field merge, risk buckets, all-sources-failing, a malformed single source, JSON round-trip, region pass-through and cancellation. A first CI run caught one inverted assertion in the new test (the implementation was right); a test-only follow-up commit fixed it. The branch now also parses and analyses locally against Dart 3.13.7 under `flutter_lints` before CI. Real CI: `flutter analyze` No issues found, **397 tests passed**, coverage **54.75%** (floor 40%, `lib/common` 97.71%)
* **Still needs a device**: no Android smoke test ran here. The rule pickers and the on-demand lookup are UI paths, so installing this build, opening a saved rule and running the Outbound IP look-up remains the acceptance check

#### 3.3.1-pre.18

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one fixes the pre.17 startup crash: on a real device the VPN service could not start at all.

* **The service starts again.** The one-pass placeholder render introduced in the pre.14 review round shipped in pre.17 as `Regex("\{([A-Za-z]+)}")` — the closing `}` was never escaped. Desktop `java.util.regex` accepts a lone `}`, but Android's `Pattern` delegates to ICU4C, which rejects it with `PatternSyntaxException` at `PatternNative.compileImpl`. Because that `val` sat in `ServiceNotification`'s `companion object`, the failure surfaced as `ExceptionInInitializerError` the moment the class loaded, breaking `VpnService.onStartCommand` → `startProxy` before the core ever ran: an installed pre.17 crash-looped six times in six seconds and the service never left `service: idle`. CI stayed green because `app:testOssDebugUnitTest` runs on the JVM, where the same literal compiles and matches `{up}`. Both braces are now escaped, and the render moved into `NotificationTemplate`, a plain Kotlin object with no Android dependency, so a broken template can degrade the notification text without taking the VPN service down with it
* **Two gates pin the gap.** Six JUnit tests lock the render contract (all seven built-in keys, unknown keys left as written, a value containing `{up}` not re-substituted, the ICU-legal pattern itself), and `tools/diagnostics/kotlin_regex_audit.py` runs in CI to reject an unescaped standalone `}` in any `Regex("…")` literal while leaving legal `{n}` quantifiers alone (nine self-tests; 52 existing literals pass clean). Neither substitutes for a device: only ICU on Android reproduces the difference, so **installing this build and starting the VPN remains the acceptance check**

#### 3.3.1-pre.17

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one is a user-requested UI round: the notification rows get a page of their own, the diagnostics feature goes away, and the route screens read like Throne's.

* **Notification settings move up a level**: the seven service-notification rows (group name, proxy/direct speed, traffic total, the two templates, the button picker) leave the General page for their own **Notification** entry on the settings list, one tap from the drawer like every other page. The General page keeps the connection and behaviour rows
* **The diagnostics feature is deleted**: the settings entry, the network-quality and STUN pages and the domain-resolution page are gone — and the whole chain behind them, because none of it had another consumer. Dart loses `dnsResolve` on the box, the driver's `resolveDomains` and its short-lived lookup isolate; Kotlin loses the `dns.resolve` handler, the `dnsResolve` capability, `BboxResolve` and `DomainResolver`, the AIDL's `resolveDomains` method and `ICoreService`'s override. The C ABI's `Mobile.resolveDomains` stays in the core patch untouched (the throne_* surface is not the UI's to prune); `docs/bbox-bridge.md` records the removal. The dashboard's IP-quality card is unaffected — it never ran through the diagnostics screens
* **The route screens read like Throne's** (`RouteTexts.kt` / `layout_route_rule_item`): a profile row now summarises as `Default: proxy · 3 rules` instead of `Remote · 3 rules`; a rule row carries Throne's two lines — the action on top in the route palette (`route → direct` blue, direct green, `reject (drop)` red, the config purple, night variants lifted) and the conditions under it in the desktop's token language (`suffix: google.com +2 · rule-set: geosite-ir`, first value plus a count, same field order as upstream). Both wire shapes grow `defaultOutbound` so the summary is identical from FFI and channel

#### 3.3.1-pre.16

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one is the review round over the review round: two agents audited the lifecycle serialization, the data-layer fixes and the prism sync as landed, and seven findings came back.

* The two that mattered. **A concurrent reader could call into a closed sqlite handle**: the read-failure eviction closes the connection, but a second overlapping `list()` still held the same reader and would run its query against freed memory (a deterministic interleaving — two route screens and one failing read — not a rare race). `SqliteDatabase` now refuses every statement on a closed handle, which also closes the pre-existing dispose/invalidate overlap. **A lost core made the start button lie**: the worker's `lost` report leaves the instance handle in place on purpose (the recovery reads it), so the new double-start guard read "dead" as "running" and silently swallowed a user's manual start during the recovery backoff — while the swallowed start still bumped the epoch and dissolved the recovery behind it. A lost flag now separates dead from running; the epoch only counts effective transitions, so guarded no-ops can no longer stand a recovery down
* Recovery semantics restored and pinned: `serviceStop()` reports a failed service stop again (the serialization round had swallowed it), the dashboard still says Stopped either way; three new tests cover the lost→rebuild chain, a manual start landing inside the backoff window (it builds), and a start queued behind an unwinding start (the op-level guard is what stops the orphaning — an entry-level guard would pass that test, and previously none could fail)
* Smaller: `Isolate.spawn` failing on its own no longer leaks both receive ports; `KernelWorker.dispose` is idempotent and its error can no longer surface through `unawaited`; the read-demotion comment now states the real trade (no result codes → any read failure demotes, the channel answers identically); the ip-api comment names integrity — not secrecy — as the thing cleartext gives up, and where a forged answer ends up (the quality card, display only); `prism_drift.py` refuses the `--expect-diverged` + `--fail-on diverged/any` combination that could never both hold; the prism baseline records the full 40-char sha; and the changelog's preview-coexistence sentence now scopes itself to tag-path previews

#### 3.3.1-pre.15

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one catches the project up with its two upstreams: the Prism UI sync that queued behind the drift tool, and the Throne core pin moving to 1.4.1 after an API-surface evaluation.

* **Prism sync**: the three upstream commits that queued while the drift tooling was built are in the vendored copy — the feed/list fade fix (`e93fec1`), the sheet's cornerless-display foot rounding (`63450c0`), and the press fade a dropped tap runs (`5d8ed7ab`; our `press_surface.dart` lacked the `onTapCancel` wiring exactly as upstream found). The drift baseline is re-snapshotted at `5d8ed7ab`: 144 identical, `banner.dart` still the only local patch. The upstream test files and their helpers (`TestApp`/`HostScaffold`) come along, so the regressions they pin are pinned here too; `flutter_localizations` joins the dev dependencies for the helper's delegate
* **Core pin moves** `36b6bc4` (10-31) → `3bbe551d` (the `1.4.1` tag, 11-06, 36 commits). The evaluation that cleared it: the self-owned `throne_*` bridge is applied as purely additive file copies with zero imports of core internals, `core/mobile` is **byte-identical** between the two refs (63 exported symbols unchanged — the desktop's new connections/warp/routing APIs live outside the gomobile surface), and `build_android.sh` is unchanged, so the AAR's Java contract and the Dart FFI ABI both survive untouched. What arrives is the dependency wave the 36 commits rode in on: sing-tun, xray-core and sing-box all moved to newer Throne forks (utls key-share fix, wireguard stall fix, XHTTP extra/import compatibility, DNS-tunnel and masque work)
* **Upstream comparison, for the record**: ThroneForAndroid's log-export crash-loop fix (`3c4f9cb7b`, a `reporting` flag so the crash screen dying does not rebirth again) is the same bug class this fork fixed in 3.1.1 with a rate-limited restart budget — ours is already in and strictly stronger, nothing to port. Of v2.0.5/v2.0.6's feature list, per-group routing with subscription import, AmneziaWG WARP and the auto-selector work are already present here; DNS-tunnel outbound types are the one gap the core bump opens (UI work, queued)

#### 3.3.1-pre.14

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one is the review round over the whole branch: three parallel reviews covered the Kotlin host and the FFI boundary, the Dart data layer and its tests, and the UI-kit rename plus the tooling. No feature change.

The kernel lifecycle is the one that mattered. A reload that arrived while a start was still unwinding used to tear down the instance that start was about to produce and then silently do nothing — the dashboard said Started, the tunnel was dead, and no heartbeat would ever notice (the stop had turned the heartbeat off). Three findings shared that root:

* Lifecycle commands (`start` / `stop` / `reload`) now run **one at a time** through a serialized chain in `KernelService`: a command that lands while another unwinds waits for it and re-validates the world when its turn comes, so a stop behind a start still stops, a reload behind a start restarts the live instance, and a reload behind a stop does not pull the tunnel back up. A double start while the core runs is a no-op instead of overwriting the instance handle (which orphaned the live core inside the worker). A delayed heartbeat recovery compares the epoch it recorded when the core was lost against the current one, so a stop-and-restart by the user while the backoff sleeps cancels the recovery instead of reloading a tunnel the user just brought up. Four new tests pin the sequence
* The route-profile source had the same shape of bug on the data side: two concurrent first reads (two route screens opening at once) each ran the attach, and the loser's SQLite connection was cached over and never closed. The attach is now memoized into one in-flight future every caller joins. A reader that fails mid-read is closed and demoted to the channel for the rest of the run (SQL cannot heal inside a process), instead of staying cached and throwing on every read
* `kernel_worker` no longer leaks the spawned isolate when startup times out (it keeps the handle now and kills it, closing the events port), and the per-domain address iterator is released explicitly like every other temporary wrapper in the FFI layer
* The outbound picker on the rule editor reports a failed `groupNodes` through the box instead of dying as an uncaught async error

Three gates or sources were quietly broken:

* The **ip-api.com quality source** was switched to `https://` in the governance round — but the free endpoint answers 403 with "SSL unavailable for this endpoint" (verified live), so the source has been dead since, hedging away a request in the first wave on every lookup. It is back on `http://` with a comment that states the trade (the egress lookup's ip-api provider already makes the same one; the reply carries no secret), and the comment that claimed it "may refuse" and sat "in the last wave" — both false — is gone
* **`prism_drift.py` check mode now fails closed**: an emptied or mis-counted baseline manifest used to make every category zero and pass CI. It validates `files` is non-empty, `file_count` matches, and the commit is recorded, and a new `--expect-diverged banner.dart` turns the budget check into an identity check — a second patched file traded for banner.dart no longer fits under `--max-diverged 1`
* **`release.yml`'s tag dedup classifies `git ls-remote`'s exit codes**: 2 = free (proceed), 0 = exists (refuse), anything else retries three times and refuses to publish — a TLS blip used to read as "tag is free" and a re-dispatch could have clobbered a live release

Smaller honesties: the egress card's "last checked" reports when the answer was actually measured (a served-from-cache or failure-path answer used to be stamped "just now"); the notification template renders placeholders in one pass, so a profile name containing `{up}` can no longer be eaten by the rate substitution; `CONTRIBUTING.md`'s local coverage gate matches CI's `--min 40`; and the changelog's preview-coexistence sentence now describes what actually happens instead of contradicting itself.

Still open by decision: a Flutter-engine death leaves the Dart-owned core unowned (the widget's stop button cannot close it until the process dies — adopting the numeric handle into the host is the fix and changes a contract, so it wants its own round), `resolveDomains` on a stale handle after a stop leans on the Go side's panic guards being total, and the vendored AAR's view channels (`io.flrone/ghostty|openconnect|terminal`) have no in-repo counterpart to audit — an AAR string scan in CI is the answer when it lands.

#### 3.3.1-pre.13

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one fixes the notification buttons dialog that pre.12 shipped broken, and turns the notification text into something the user writes.

* The **notification buttons** dialog no longer crashes on open. The in-house `AlertDialog` renders its body on a `Surface`, not a `Material`, so `CheckboxListTile`'s `ListTile` reached `Material.of(context)!` and threw "Null check operator used on a null value" (release builds skip the `debugCheckHasMaterial` assert, so it surfaced as that null check rather than the assert message). The picker's body is now wrapped in a transparent `Material`
* The General page gains a **Show proxy speed** switch (`showProxySpeed`, default on). Off hides the proxy rate line; the cumulative total under it stays governed by **Show traffic total**, so the notification can be title-only, title + total, or title + rate
* The title prefix becomes a **title template** (`notificationTitleTemplate`): `{title}` is the profile name (or "Switching…") and everything else is literal, so `🚀 {title}` reads `🚀 Tokyo 01`. An existing `notificationTitlePrefix` is folded in on read as `<prefix> {title}`, so upgrading users keep their prefix without re-entering it
* A new **notification content template** (`notificationContentTemplate`) replaces the built-in speed line when set. Placeholders: `{title}`, `{up}`, `{down}`, `{directUp}`, `{directDown}`, `{totalUp}`, `{totalDown}`; a multi-line template uses the expanded (BigText) style. Empty keeps the built-in line and the switches above, so the two ways of shaping the body never fight
* Both templates and the switch ride the same `settings.set` channel as the other notification rows, apply on the service's next update (no restart badge), and are covered by the settings audit, the i18n gate (zh entries included) and widget tests

#### 3.3.1-pre.12

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. This one is the structure-audit round: the follow-ups the link-by-link review of the #19 data path asked for, with no feature change. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open — it now has a data-layer section with the exact commands.

The review found three structural risks (a schema gate that only compared version numbers, a versionCode scheme previews can never come back from, and SQLite reads on the UI isolate) and a tail of smaller ones. This lands the ones that did not need a device in the loop, plus the notification customisation round:

* The service notification gains three customisation rows on the General page: a **title prefix** (`notificationTitlePrefix`, prepended to every title — profile name and "Switching…" alike, empty = off), a **cumulative traffic switch** (`showTrafficTotal`, the up/down total under the rate line), and a **button picker** (`notificationActions`) — the five buttons (stop / previous / next / switch / reset) were already stored and read by the service but had no UI to change them; the picker shows the first three of the enabled ones in the host's fixed order, and an empty selection means no buttons. All three apply on the service's next notification update, so none raises the restart badge; all three ride the same `settings.set` channel and are covered by the settings audit and the i18n gate (zh entries included)
* `schema_audit.py` now parses Room's exported schema JSON and column-checks every SELECT in `flutter/lib/data/*_dao.dart` — a migration that renames or drops a column the SQL mentions by name fails the push instead of dying silently behind the channel fallback (previously only the version number was compared, and the version staying at 19 was exactly the case nobody would catch)
* Preview tags are capped at `-pre.998` in `release.yml`: 999 is the stable slot, and a `-pre.999` would have built the same versionCode as the stable release of that version; README now states the one-way rule (a preview never installs over the stable release it belongs to — `INSTALL_FAILED_VERSION_DOWNGRADE` by design)
* `data.path` no longer opens (and migrates) Room's database on the main thread — a new `respondIo` wrapper runs the block on `Dispatchers.IO` and replies on the main thread; `settings.get` moves with it (a cold read loads its JSON document from disk)
* A failed SQLite attach is now classified: a schema version mismatch is permanent for this run, while a cold-start `data.path` race or a locked file is retried up to three reads and gets a fresh budget every time the app resumes; `invalidate()` re-attaches from scratch for flows that replace the database file
* The read connection's `busy_timeout` drops from 2 s to 250 ms: until the connection moves to a DB isolate, that wait runs on the UI isolate, and anything longer falls back to the channel — which answers off the main thread anyway
* `readOnly` now defaults to true in both `openAt` and `openDatabase` (every production caller already passed it; only the defaults and one comment disagreed), the speed-test defaults are `https://` (both endpoints verified to serve TLS), and `TrustAllManager` carries the rule that every call site stays behind `net_insecure`
* The coverage gate can hold per-directory floors (`--min-dir lib/data:NN`) and prints a per-directory report; the locale audit runs on every push as a non-blocking report (885 known gaps, now visible instead of invisible)
* `docs/device-checklist.md` gains the data-layer section: overwrite-install failure codes, post-migration column drift, WAL concurrency and pulling the database off a debug package to confirm `PRAGMA user_version`
* New widget tests cover the three notification rows: the switch and the prefix write through `settings.set` without the restart badge, and the button picker saves in the host's fixed order regardless of the order the checkboxes were touched in

`BuildConfig.VERSION_CODE` was also re-checked statically: the updater filters candidates by version name first (`Semver.compare(version, installed) > 0`), so a device on this preview is never offered 3.3.0 regardless of how AGP fills the code. Still open, by choice: the DB isolate migration (the review's P0-1 — it waits for real-device numbers from the checklist above), the one cleartext IP probe source (`http://ip-api.com/json`, a user decision), and the missing `10.json` schema export (pre-dates the repository).

#### 3.3.1-pre.11

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one starts reading route profiles straight from Room over `dart:ffi`, with a transparent fallback to the existing channel.

The data layer had a `GroupsDao` but no route-profile access, while `RouteProfilesPage` still read through `routes.list`. This adds a `RouteProfilesDao` that reproduces the host's `list()` in SQL, and one `RouteProfilesSource` entry point: prefer a read-only SQLite connection at the path returned by `data.path`, and fall back to `routes.list` on any failure so the page never sees an error.

* `route_profiles` left-joined to `route_rules` for `ruleCount` / `simpleRuleCount`, and `current_route_id` decoded from `settings.value`; the wire shape matches `BboxRoutes.list()` field for field, so the fallback is invisible to the UI
* Read-only `DataLayer.attach`, a schema-version check, and total fallback — including an empty `route_profiles` table, which the host would otherwise seed on read
* `BoxController` owns the connection and closes it on dispose; `data.path` is wired on both the Dart and Kotlin sides
* The `NOT WIRED` comments, `docs/bbox-bridge.md` and the `3.3.1-pre.1` changelog note now describe the real state
* New DAO, source and fallback unit tests. CI is green end to end: `flutter analyze --fatal-infos`, `flutter test --coverage`, the coverage floor, Kotlin unit tests and the debug build, AAR API scan and cgo preamble checks. Physical-device checks — WAL concurrency with Room, the `data.path` version and migrated column names — remain open

#### 3.3.1-pre.10

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one lands the code review's fixes — the failed start, the hand-over timing and the blocking DNS lookup — with tests for the parts that had none.

A review of `main..feat/ffi` found two problems worth blocking on and six worth fixing. A failed core start left the notification claiming a tunnel that was not there, and one domain lookup could freeze the driver's one-second heartbeat for up to ten seconds. Both are fixed, along with the handshake timing around them and the loose ends the review listed.

* A failed core start now stops the foreground service too, and a hand-over that cannot become ready is rolled back to the bridge — no more "Connected" with nothing behind it
* Domain lookups run on their own short-lived isolate instead of the heartbeat, capped at one batch; status snapshots, loss detection and reloads no longer queue behind a slow name
* The hand-over polls a read-only service state instead of guessing one second, a refused VPN fails fast rather than waiting for a slow config build, and overlapping rate pushes are dropped
* The speed-test screen labels the cleartext lookup source and the two options that currently fall back; an operator name without an AS number is no longer truncated
* Tests cover the whole handshake path (8 Dart) and the new IP parsers (10 Kotlin). 326 Flutter tests, every CI audit and `flutter analyze` are green

#### 3.3.1-pre.9

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one stops computing memory and asks Android, and fixes two things behind the slow IP card.

The memory card went through three arithmetics, and each one was wrong for the same reason: the core's figure is the heap the Go runtime has *mapped*, not a share of what the process has resident. On a 286 MB process it read 319 MB, so any sum built on it produced a part larger than the whole.

* The panel now shows what `Debug.MemoryInfo` reports and does no arithmetic of its own: the process total, and its split by allocator — the app's heap, native allocations (the core runs there), and the rest. The four add up because the platform produced them
* The IP card was held for 48 seconds by one source whose name did not resolve: `Dns.SYSTEM` blocks inside `getaddrinfo` and nothing can interrupt it, while the probe waits for its children. Lookups now have a two-second deadline
* "Lookup provider" in the speed-test screen was written to `exit_lookup_provider` and read by nobody. The chosen provider now goes to the front of the race; ip-api, ipapi.co and freeipapi gained parsers

#### 3.3.1-pre.8

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one makes the memory card add up, and stops the IP card from waiting on a source that is not answering.

The memory card read 327.2 MB total on a 286.1 MB process, with a 319.2 MB core. The core's figure is what the Go runtime has *mapped*, not what is resident — different quantities, and the mapped one can exceed RSS. Using it as a share of the process produced a part larger than the whole.

* The process is the headline again, split into the app's heap, the core's share capped at what is left, and the rest (native allocations, graphics, shared pages). Every figure adds up, and no part can exceed the whole
* The IP card waited 3.5 s for the preferred source before a fallback was allowed to win, even though the fallbacks had already replied — 3.5 s of skeleton on every connect. The preferred source now has 1.2 s, and the whole probe 5 s
* A resolved address is cached for five minutes instead of thirty seconds. A route change still forces a fresh probe, so the previous exit's address is never shown

#### 3.3.1-pre.7

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one puts the memory card back on the arithmetic it started with.

pre.5 made the headline the process RSS and pre.6 made `app` the process minus the core, so the card read 283.3 MB for an app whose own heap is 13.7 MB. RSS is the whole process — ART heap, native allocations, the graphics driver, the Go heap, shared pages — and none of that is "memory this app uses" to the reader.

* The headline is `app + core` again: the ART heap plus the core's own heap
* What pre.6 added stays: the core's figure comes from the driver's status feed, not from an HTTP call to an API that is off by default
* The caption now says where the rest of the process goes, so a small total above a large RSS row reads as two different questions instead of a contradiction
* A core that reports nothing still reads as unknown rather than 0 B

#### 3.3.1-pre.6

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one is about where the core's memory figure comes from.

The core's share was read over HTTP, from the clash API. That API is off by default — `core_box_clash_api` starts at `-9090` — so the call spent a five-second timeout on an IO thread every two seconds and came back empty, which the panel then had to print as zero or unknown.

The core has been reporting its own heap all along, in the status snapshot that already carries the rates, the totals and the goroutine count. In FFI mode the driver is the only side holding the instance handle, so the channel cannot ask it; Dart can, and now does:

* `core` in the memory event is the driver's own figure, and `app` is the process minus it
* The bridge no longer calls the clash API in FFI mode — it was asking a question the driver answers every second, more slowly
* The HTTP path stays for the case without a driver, where there is nothing else to ask

#### 3.3.1-pre.5

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one is about the memory panel's arithmetic.

The panel built its headline out of two numbers: the app's ART heap and the core's own figure. On a 283.3 MB process the heap is 13.7 MB, so it announced a 13.7 MB total one row above a row that said 283.3 MB, and drew a bar claiming the app held a twentieth of what it did.

* The headline is the process now — the figure the RSS row states, and what "memory" means to the reader
* `app` is the process minus the core's share, so the parts still add up to the total instead of counting the core twice
* A core whose API is off reports nothing; that share now reads as unknown rather than "0 B", and the caption says it stays inside the process figure

#### 3.3.1-pre.4

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one is about how long the tunnel takes to come up.

Tapping connect used to run the two halves one after the other: Android brought the service up, and only then did Dart build the config. They have nothing to say to each other until the core asks for the tun, so they now run at the same time — the service's process start, notification and receiver registration are spent while the config is being built instead of in front of it. The screen is also told the tunnel is up the moment the core is, rather than after the running-config facts have been written to the store.

* `service.start` and `config.build` are issued together and awaited together; a failure in either still ends the start with nothing left running
* The `core started in` line now carries the split (`service`, `config`, `instance`, `start`) so the next round has numbers instead of a total
* The sing-box dashboard is unpacked at app start instead of at the first connect. It is 46 files out of the APK, once per install, and it used to sit inside `config.build` — on the one path the user is watching. `install()` is now synchronized, so the start that overlaps the prewarm cannot unpack into the same directory
* The wait for the live `VpnService` polls every 10 ms instead of 50 ms; the service registers itself in the first line of `startProxy`, so the poll was mostly measuring its own interval

#### 3.3.1-pre.3

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one corrects pre.2.

pre.2 stopped the service's zeros from overwriting the driver's figures, but it did so for every dashboard event — including the driver's own. Both feeds reach the same handler, so the merge kept the *previous* values and, once connected, nothing on the home cards moved again: no start time, no totals, no rates.

* The two feeds are told apart where they are subscribed: events from the kernel service are marked as the driver's and applied as-is, and only the channel's copy is merged
* A regression test drives both feeds through the same handler — the driver's numbers land, the service's zeros do not, and the mode still comes from the channel

#### 3.3.1-pre.2

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one is about the home cards' figures.

In FFI mode the service keeps running — it holds the tun and the notification — but it no longer owns a box. Its meter has no `TrafficUpdater`, so every number it reports is zero, and the bridge was still pushing that dashboard and a rate sample once a second. Dart's copy therefore alternated between the driver's snapshot and the service's zeros: every figure on the home cards flipped twice a second, and the sparkline sampled both values.

* The dashboard keeps the driver's fields while it owns the core — status, started time, both totals, connections, memory and goroutines — and still takes the mode, the selected profile and the system proxy from the channel, which is what persists them. A dashboard that merges back to the same map no longer notifies the UI at all
* The channel's rate sample is dropped while the driver runs, and the bridge no longer sends it in the first place

#### 3.3.1-pre.1

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.3.0. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one starts moving the data plane off the channel.

The bridge was the only way Dart could reach the database. The first table no longer needs it:

* **`groups` is read over `dart:ffi`.** `sager_net.db` is already opened `WRITE_AHEAD_LOGGING` — the app says so, and names the reason: a reader in one process running while the other writes. A connection in the Dart isolate therefore reads the same file without inventing a protocol between the two sides. The library is the platform's own `libsqlite3.so`, not sqflite, because this module's AAR cannot register a plugin: `registerScannerPlugin` exists precisely because the generated registrant is loaded by reflection and a failure there is swallowed
* **`data.path` is the one call left on the channel.** Dart cannot derive `/data/data/<pkg>/databases` without a package name it does not have. The host answers with the path and the schema version Room actually opened at, read from the file rather than the annotation — a downgrade makes those two disagree
* **`schema_audit.py` runs on every push.** A version bump on one side alone still compiles and still queries; it just reads the wrong column, silently
* **Every failure falls back.** `DataLayer.attach` returns null when the library, the path or the schema is not what it expects, and the screen keeps using the channel instead of going blank

The driver also regained what the service used to do while it owned the core:

* Running-config facts (`runningProfiles` / `runningRouteId`). Without them a node a running chain still uses could be deleted, and a group's routing change never triggered the reload that applies it
* Domain resolution for the diagnostics page, which had been answering "not running" on a live tunnel because it read a field only the gomobile start path fills
* The Wi-Fi monitor and its `wifi.state` events, so a rule that only applies on one SSID takes effect when the network changes
* The notification speed line, which `TrafficLooper` never filled in FFI mode
* The service-first race: a `START_STICKY` service that came up before Dart had already built a box of its own, and two boxes on one tun fight over the descriptor

The auto-selector panel now says the kernel holds the runtime instead of reporting "not running", and the widget speed is pushed from the same main-thread coroutine as the notification.

Writes and the other five tables stay on the channel until a device agrees with this one.

> **Correction (2026-11-07):** the four bullets above described the target slice, not a live path — at this release
> `DataLayer.attach` had no production caller, `data.path` was never invoked from Dart, and the source was marked
> `STATUS: NOT WIRED`. The first table actually wired is `route_profiles` (#19), read over `dart:ffi` with a full
> `routes.list` fallback; `groups` remains the un-wired slice. See `docs/bbox-bridge.md` for the current state.
> This note corrects the record; it is not a new build.

#### 3.3.0

The first stable release since 3.2.25. Previews pre.1–pre.13 were the test bed; the code here is the same, with the release notes written for people who do not read commit logs.

* **DNS resolves through the tunnel.** `dns.resolve` asks the running core instead of the system resolver, so a domain is answered the way the proxy would answer it
* **Scanning works again.** The camera preview no longer sits on a black rectangle: the host asks for the permission first, the screen says why a start failed, a payload that stops changing is completed instead of hanging, and the scanner plugin is registered on the engine so its channel exists at all
* **Startup is lighter.** The node catalog is no longer shipped and rebuilt on every start, and a type is named once instead of once per node
* **The memory panel tells the truth.** Process RSS is the process's own PSS; the ART heap rows moved out of the Core section, where they were being divided by the core's few megabytes and printing 1600%; the headline is what the process holds, not the heap ceiling
* Prism UI drift detection, the Flrone identifier unification and the Bettbox runtime guards that shipped through the previews are all included

3.2.x installs receive this through the in-app updater: `throne-update.json` is published alongside the APKs.

#### 3.3.0-pre.13

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one is about the memory panel's numbers.

The memory panel was printing four figures that were not what their labels said:

* `rss` carried the core's `inuse`, so "Process RSS" showed the core's few megabytes instead of the process's resident size. It now comes from `Debug.MemoryInfo.totalPss`, which counts a shared page once
* The details page divided the ART heap figures by the core's `inuse`, printing 1600% and 4000%. Those rows moved to the App section, where they belong, and the Core section now shows the one number the core actually reports
* `heapIdle` was `maxMemory - totalMemory` — headroom never allocated — not the idle part of the heap
* `stack`, `runtimeOther` and `goroutines` were hard-coded zeros with no source behind them, and are gone
* `running` and `remote` were never sent, so the release-memory button could not appear at all

The headline figure is now `app + core`, the memory the process holds, instead of the ART heap ceiling reading as if it were current use.

#### 3.3.0-pre.6

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. Scanner plugin registration.

`MissingPluginException(No implementation found for method state on channel dev.steenbakker.mobile_scanner/scanner/method)` is what the scan screen reported on a device. The channel only exists after `MobileScannerPlugin.onAttachedToActivity`, so the plugin has to be on the engine **and** attached to the activity; Flutter finds the module AAR's `GeneratedPluginRegistrant` by reflection and swallows a failure there (one warning, then nothing), which is why the screen showed a black preview instead of an error.

* The activity now registers the scanner plugin explicitly after `super.configureFlutterEngine`. The engine keys plugins by class, so this is a no-op when the registrant already ran, and it is what creates the channel when it did not
* If the plugin class is missing from the build at all, one line is logged (`scanner: … is not in this build`) instead of the failure disappearing into a warning
* Release builds keep `io.flutter.plugins.**` and the plugin's package, so shrinking cannot remove either side of that reflection
* The permission-first start and the on-screen reason from pre.5 stay: with the channel present, a denied permission now says so instead of leaving a black rectangle

Both AARs were checked locally: the module POM lists `dev.steenbakker.mobile_scanner:mobile_scanner_release:1.0`, the plugin AAR contains `MobileScannerPlugin.class` and the module AAR contains `io/flutter/plugins/GeneratedPluginRegistrant.class` — so packaging is right and the missing piece was registration at runtime.

#### 3.3.0-pre.5

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one is about the black camera preview.

The scan screen no longer sits on a black rectangle without saying why:

* The camera is started by the screen itself, **after the host has answered the camera permission** (`permissions.camera`, a `RequestPermission` launcher on the activity). mobile_scanner asks too, but its request only completes when the host forwards the permission result — a request that is never answered leaves `MobileScanner` on its black placeholder with `error == null`, which is exactly the "scan does nothing" symptom
* The preview area now reports state: a spinner while the camera starts, the plugin's own exception or the denial message when it fails, and after five seconds a hint to check the camera permission in the system settings plus a retry button
* A denied permission says so instead of leaving a black box

If the preview is still black after this, the message on screen names the cause (permission, or the plugin's exception text), which is the same thing `adb logcat | grep -iE "mobile_scanner|CameraX"` would tell us.

#### 3.3.0-pre.4

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This one fixes QR import.

Scan import could hang forever on a code whose text is not a URL, a JSON object or a share link:

* The scan screen assembles the frames of one QR and asks the bridge when the payload is complete. That decision only recognised a handful of prefixes — `http(s)://`, `{`, `sing-box://`, a share link — so a **base64 subscription** or a YAML document never completed: the screen sat at "0 / 1" while the camera's repeated frames were appended to the buffer over and over
* The assembly now also treats "this frame added nothing" as completion — a symbol that stopped changing is complete, whatever its text looks like — and a frame the buffer already holds is not appended again (the camera's A,B,A,B cycle used to build "ABAB")
* A payload that fails to import is no longer retried on every camera frame, which only flashed the same error; the same code retries after a short pause, a different one immediately

`BboxScanChunksTest` covers the link and URL shapes, the base64 case, multi-frame order and the session reset. If a **share link or subscription URL** still fails to import after this, the cause is the camera rather than the assembly — `adb logcat | grep -iE "mobile_scanner|CameraX"` says which.

#### 3.3.0-pre.3

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. No screen changes: the catalog stops parsing every node's outbound JSON.

* `ProxyEntity.displayType()` reads a row's outbound JSON to name its type, and the catalog called it once per node — a 3000-node subscription parsed 3000 configs on every catalog rebuild, which happens at startup and after every subscription refresh. The label is a property of the outbound class, and the stored `type` selects that class, so one row per type now answers for all of them. `custom` is the exception (its label comes from its own subtype and config type) and is still resolved per row
* The display name now comes from the name column instead of `displayName()`, which parsed the JSON to answer what the column already holds. The parse stays for the rare row with an empty name, where the address is the only label
* A row whose outbound cannot be parsed now renders with its stored type. Before, one malformed row threw out of the mapping and the caller turned that into an **empty catalog** — every group disappeared
* `BboxCatalogTypeLabelsTest` pins the per-type cache and the `custom` exception

#### 3.3.0-pre.2

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. No screen gains a feature here: this is the memory pass over the bridge and the package cache.

Startup no longer carries the node catalog, and the one-second sample no longer rebuilds it:

* `ready` answers with **group counts** (`nodeCount`, and `timeouts` for the dashboard chip) instead of every node row. The Proxies screen asks for the rows with `groups.visible` and gives them back on close; the rule editor's outbound picker asks `groups.nodes` for names (id + tag) only. The rows cost **134 B per node** on the wire — 391 KiB at 3000 nodes, 652 KiB at 5000, 2.6 MiB at 20000 — and three copies were alive while they were built (Kotlin model, wire maps, Dart decode)
* The first event-pump emission repeated exactly what `ready` had just returned, so the first frame built and decoded the whole catalog twice. The pump now stays silent until `ready` answers, and seeds its comparison baselines from that answer
* The 1 Hz rates sample used to rebuild `profilesWire` + `groupsWire` and structurally compare them with the previous copy — once a second, for nothing. The catalog half now rebuilds only when `BboxBridge.catalogRevision` moves (a repository change, or a visibility toggle), and `wireKey` compares that revision instead of hashing every node
* `json()` / `rows()` no longer re-normalize what the channel boundary already normalized: arrival deep-copied the startup payload a second time
* Memory pressure now reaches Dart. `onTrimMemory` emits `memoryTrim` and the UI clears its decoded-image cache — ART's `gc`/`trimHeap` cannot collect Dart objects — and a low-RAM device gets a 24 MiB image budget instead of 50 MiB
* `PackageCache` builds its listing on first use instead of during `Application.onCreate`, and no longer asks for `GET_META_DATA` (nothing reads an app's meta-data bundle)

**Not in this pass:** the per-node wire compaction (tuple encoding or a typed Dart node model) and the catalog's per-node `displayType()` parse. Both only affect the Proxies screen now that the rows are lazy, and the parse cannot be dropped without changing the type labels the UI renders (`AnyTLS`, `Auto Selector`, `Chain Proxy`, a custom config's subtype).

Tests: `BboxGroupsWireTest` pins both payload shapes and the picker list, `platform_value_test` gains the no-second-copy guards, and the Flutter suite is 298 tests.

#### 3.3.0-pre.1

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open.

The first v3.3.0 capability is a diagnostics tool rather than a copied page: **domain resolution through the running tunnel**.

* **Settings → Diagnostics → Domain resolution** resolves a list of names (one per line, commas or spaces work too) inside the core process, through the running box's `dns-direct` transport. That pinning is the point: a kill switch blocks the OS resolver, and a running Tun answers it from fakeip, so asking Android would report the tunnel's own fake address back as the answer
* Without a running box the page says "connect first" instead of resolving against the phone's resolver and presenting that as the tunnel's answer. 32 domains per request, 16 at a time, 5 s each — the core's own limits
* The new `dnsResolve` capability is the one diagnostics entry that is on; the vendored quality and STUN pages stay switched off
* **Why not the "Network quality" page** the roadmap had queued: the pinned core (`36b6bc4`) and upstream `dev` (`a973efe`) both export only `StartURLTest` / `StartIPTest` / `StartSpeedTest` — there is no `NetworkQualityTest` to call, so the page's `quality.start` contract could only be answered by inventing numbers. The reconnaissance note in `docs/roadmap.md` is corrected, and the raw DNS editor that was the documented fallback already ships in the DNS settings page
* No core change, no new permission, no schema asset: one AIDL method (`resolveDomains`), one `:bg` resolver, one bridge object, one page. `DomainResolverTest`, `domain_resolve_test.dart` and the navigation render pass cover the wire contract
* This is the first preview of the 3.3.0 line and it carries everything from the 3.2.26 previews — the Bettbox runtime guards, the Flrone rename, and the Prism UI drift gate. The 3.2.26 previews were never promoted to a stable release, so 3.3.0 is the version that reaches users of 3.2.25

#### 3.2.26-pre.4

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. No app code changed: this preview corrects the Prism UI baseline that pre.3 pinned to the wrong commit and tightens the gate that guards it, so the APKs are otherwise equivalent to pre.3.

The pre.3 drift report measured the wrong thing, and this release fixes the measurement:

* The vendored `flutter/lib/ui` matches `chen08209/prism_ui` @ `946af6d` (2026-11-01) file for file, except for one patch. pre.3 pinned `63450c0` — two commits later — so upstream's own progress was reported as our drift, and three files that are simply older than the tip were labelled "intentional forks". `prism_upstream.lock.json` now records the vendoring commit and the reviewed upstream tip as separate fields, which keeps "we patched this" and "we are behind" from collapsing into one number
* Corrected, verified numbers: **144 identical / 1 patched / 18 local-only / 0 removed**. The one patch is `banner.dart`: a notice with no action no longer stands between a press and the page under it
* The two upstream commits since the snapshot (`e93fec1` list/animation fixes, `63450c0` floating-sheet corners) touch four files and are deliberately **not** taken here. `docs/prism-upstream.md` lists each file, what upstream changed, and why the sync is queued — including the fact that the vendored `keyed_animated_list.dart` predates `scrollCacheExtent` forwarding, so `dashboard.dart`'s argument is currently dropped
* The tool gains an `upstream` mode that compares a checkout against the baseline (deliberately kept out of CI, since it needs network and a clone), shader-key normalization so the vendored asset path stops counting as drift, and `--max-diverged`. CI now fails both on a dropped upstream file and on a second unrecorded patch, instead of only the former

#### 3.2.26-pre.3

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open. This preview carries no app-code changes — it validates the new upstream-drift tooling and CI gate; the APKs are otherwise equivalent to pre.2.

Prism UI is now tracked, not guessed:

* `tools/diagnostics/prism_drift.py` measures the vendored `flutter/lib/ui` against a **pinned upstream baseline** (`chen08209/prism_ui` @ `63450c0`, one commit past `v0.1.2`). The committed baseline manifest and lock file let CI run the check fully offline; it reports 138 identical / 7 diverged / 18 added / 0 removed, and fails the build only if an upstream file is dropped locally (never intended)
* `docs/prism-upstream.md` records *why* the kit is vendored instead of pulled from pub.dev, the disposition of every one of the 7 diverged files (4 intentional forks, 2 mechanical vendoring changes, 1 low-risk upstream fix — the `sheet.dart` floating-foot rounding — we have not taken), the 18 local-only extension files, and the sync policy (no auto-merge; re-baseline only on a deliberate pull)
* CI runs the drift check on every push and uploads the report as an artifact, so future drift is visible the moment it appears

#### 3.2.26-pre.2

> **Preview build for testing only.** Published as a GitHub prerelease with no `throne-update.json`; the in-app updater still offers 3.2.25. Install manually from Releases, and do not use it as a daily driver. CI is green, but the physical-device checklist (`docs/device-checklist.md`) is still open.

Naming unification: the project is now consistently **Flrone**.

* The Flutter module package `b_box_ui` becomes `flrone` (all Dart imports), its Android package and AAR coordinate `io.ericlee.bbox_ui` become `io.flrone.ui`, and the two bridge channels become `io.flrone/box` / `io.flrone/events` — both ends, the design docs and the contract audit stay in sync.
* Gradle's `rootProject.name`, APK filename prefixes and CI artifact names are now `Flrone-*` instead of `Throne-*`; the log-export header, READMEs and governance documents use Flrone alone.
* **Deliberately unchanged**: `applicationId` stays `com.throneflclash`, so this preview still installs over 3.2.x and keeps subscriptions and backups. The GitHub repository name and all URLs are unchanged. Upstream package names (`io.nekohasekai.sagernet.*`, `moe.matsuri.nb4a.*`), Kotlin class names, translated strings that name upstream formats (`Throne-Link`, `.thrbackup`, "Throne-only"), historical CHANGELOG sections and vendored manifests are not rewritten.
* Historical planning documents keep their original identifiers and now carry a note pointing at the current values.

#### 3.2.26-pre.1

> **Preview build for testing only.** It is published as a GitHub prerelease and deliberately does not write `throne-update.json`, so the in-app updater keeps offering 3.2.25. Install it manually from Releases; do not use it as a daily driver. It has passed CI but has not gone through the full physical-device checklist (`docs/device-checklist.md`).

Runtime work ported from Bettbox, all confined to the Dart layer:

* A tag-scoped `Debouncer` / `Throttler` now coalesces repeated bridge round-trips; subscription refreshes get bounded retry with a per-attempt timeout
* A visibility gate holds high-frequency rebuilds while the app is backgrounded and replays their aspects once on resume, instead of rebuilding the dashboard for every push the Kotlin side delivers off-screen
* Config edits have a validated path (`profileWriteGuarded`): JSON is checked before it reaches the core, the previous content is retained, and a rejected write rolls back. An `AtomicFileWriter` provides tmp-file/validate/rename semantics for future Dart-side file writes
* Startup/framework errors now surface in the same banner the bridge uses, and the decoded-image cache is capped at 50 MiB
* New unit and performance-budget tests cover the debounce, throttle, retry, refresh gate, validation, atomic write, rollback and large-payload normalization

Release plumbing, needed before a preview can be published safely:

* `release.yml` derives the `preview` channel and GitHub prerelease flag from a `-pre.<n>` version, feeds the matching build number into `android-build`, and refuses a tag whose base version disagrees with `nb4a.properties`
* `publish_release.sh` marks preview releases with `--prerelease`, keeping them off `releases/latest` and out of the self-update channel
* Previews published from a tag keep the normal package name, so installing one replaces the stable build (same signature); only the preview workflow's dispatch builds carry the separate debug package name, and only those install alongside. The signature is unchanged from 3.2.x throughout

Repository governance: multi-language README index, `SIGNING-POLICY.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, PR template, Dependabot config, issue-template config, rewritten `AUTHORS`, CI coverage and generated-model guards, and fixes to stale version/packaging claims in the planning docs.

Not included in this batch (deliberately): the application-id rename, removal of the dormant FFI subtree, `QUERY_ALL_PACKAGES` / targetSdk changes, telemetry, and the physical-device verification pass.

#### 3.2.25

* Local restore asks for the file instead of replaying whatever this process created last: `backup.open` opens the system picker, reads the selection, and accepts both the JSON envelope the local "Backup" entry writes and a `.thrbackup` container. Before, the local entry only returned a backup still held in memory, so after a restart it answered "No backup to restore" and the file the user saved could never be chosen
* Backing out of the picker now asks nothing further: it used to fall into the same "no backup" dialog, which read as a failure rather than a cancellation
* A subscription import or refresh drops repeated nodes inside the batch: the duplicate key is the desktop's (the JSON link without its tag), so one server listed under several remarks — or twice in one body — becomes one row. This is per batch only; duplicates already stored across updates remain the subscription's `removeDuplicates` option's job
* The "filtered out by name" line counts only the name filter again; deduplicated nodes are logged instead of inflating that number

#### 3.2.24

* The bridge drives the core again. `KernelService` no longer claims the service on start-up (`ffi.mode` stays off), so `BaseService` runs `ProxyInstance` itself: this is the path that kept the tunnel up before the FFI rewrite, restored here without deleting the FFI driver — it stays behind `kFfiDriverEnabled` for a later, device-verified return
* Nothing on the Dart side opens `libthrone.so` in bridge mode: the kernel log stream and the status events are no longer subscribed from the FFI message port, so the channel's `logs`/`rates` pushes are the only source and cannot be duplicated or raced by a second driver
* The start/stop/reload calls fall back to their channel branches (`service.start`, `service.stop`, `service.reload`, `state.setMode`, profile/group selection), which is what the UI already used before the FFI path existed
* The restart-loop fixes stay in place for the FFI path (alive probe, non-sticky error channel, bounded recovery) and the lifecycle breadcrumbs keep writing `[lifecycle]` / `[service]` lines, so a future switch back has the diagnostics it needs

#### 3.2.23

* The heartbeat stops killing a core that is running: a status read that failed was reported as an empty snapshot, which the driver read as "the kernel is gone" and answered by closing a tunnel that was carrying traffic. The read now answers an `alive` marker when it panics, and a new `throne_Instance_alive` asks the cheap question — is this box still started — before a miss is counted, so only a core that really stopped is restarted
* The exit probe no longer runs several five-source races at once: a state that changed faster than the answer started a new round per second (fifteen TLS connections and a fresh dispatcher each time) while the phone was already busy with the tunnel. Rounds are serialised and the second caller reads the cache the first filled
* The probe keeps one HTTP client per route instead of building and shutting one down on every check, and `invalidate()` drops the pooled sockets of the route that just changed
* A restart loop can now be read out of the log: the driver writes `[lifecycle]` lines (start, stop, reload with its reason and origin, heartbeat loss, start failure) and the service writes `[service] state -> …` on every transition into the same `core.log` the log screen shows — the core closing on its own left no trace of who asked for it

#### 3.2.22

* Fixes the service that restarted every few seconds and never stayed up. Two faults each closed a box that had just come up, and the recovery started it again
* The FFI error channel no longer keeps an old message: `throne_last_error` hands the text out once and clears it, `Instance.start` / `close` / the instance factories clear it on entry, and the once-a-second status reads keep their panics out of it. A single failure — even a panic inside a status poll nobody checks — used to fail every later start, and the failed start closed the box it had just opened
* The heartbeat no longer counts raw misses: a status only answers once the box is up, which takes seconds (tun, rule sets, xray assets), so three misses in three seconds read as a lost core. A miss now counts after a 12 s grace from the start and 8 s since the last good beat
* Automatic recovery is bounded and backs off: the first restart is immediate, then 10 s, then 30 s; after three attempts in a row that never held a minute the failure is reported to the UI instead of retried, and the lost event carries the kernel's own message so the reason is visible

#### 3.2.21

* The status card asks every IP source at once instead of trying three in sequence: the richest one (ipwho.is) gets 3.5 s on its own, the first fallback that answered takes over after that, and the whole probe gives up at 8 s — a blocked endpoint used to cost up to twelve seconds each
* Two reachable-where-it-matters sources join the list (uapis.cn, geojs.io), so a phone that cannot reach the international endpoints still shows its exit address; the card and the details screen now name the endpoint that actually answered rather than always claiming ipwho.is
* The probe closes the HTTP client it opened for each check; its dispatcher threads and pooled sockets used to outlive every request
* The network-speed sparkline is sampled once a second while the service runs, the way Bettbox's `tick1s` does: an idle tunnel scrolls to zero instead of freezing on its last peak, and a burst of pushes can no longer stretch the half-minute window
* Stopping the service clears both sparkline windows, the live rates and the totals, so the next session draws a curve of its own instead of continuing the previous one

#### 3.2.20

* Rebuilds the package on the current `main`, so the installable APKs match the branch you ship from: this release carries every 3.2.19 fix and nothing else that changes behaviour
* The only commit after 3.2.19 is a cleanup of the selection writes: `select()` and its awaitable twin carried the same body, so the "switch a running service to the new node" broadcast could drift between the two paths; both now call one `applySelection()` and one `postSelectionUpdate()`

#### 3.2.19

* Fixes the crash `type '_Map<Object?, Object?>' is not a subtype of type 'Map<String, dynamic>' in type cast`: `StandardMessageCodec` decodes native maps into `_Map<Object?, Object?>`, so every channel reply is now normalised recursively (`normalizePlatformValue` / `asStringKeyedMap`) instead of being cast, with `TypedData` payloads preserved
* Fixes `Bad state: configure tun interface: bridge: platform callback failed`, which had three separate causes: the FFI start path never registered `DataStore.vpnService` (it returns before `startProcesses()`), `service.start` replied before the service existed, and `throne_TunOptions_toJSON` panicked on the nil `TunPlatformOptions.HTTPProxy`
* `service.start` now waits for a live `VpnService` (8 s, then fails loudly) instead of posting an intent and returning, so Dart can no longer start the core before the tunnel owner exists
* `throne_TunOptions_toJSON` reads the HTTP proxy getters only when the option is enabled (they dereference a nil pointer otherwise); the panic used to empty the whole TUN spec, so `VpnService.Builder` failed with "End of input at character 0"
* Stopping the service releases the kernel's cached tun descriptor (`Core.stopTun()` in `killProcesses()` and `onDestroy()`); without it the second start reused a closed fd and skipped establishing `tun0` while the dashboard still said Running
* The outbound mode switch now sticks: `BboxKernel.setMode` refreshes the bridge state and `dashboardWire` reads the stored mode instead of its cached copy, so the chips no longer snap back to the previous choice after the per-second state push
* `openTun` failures are logged with their reason instead of returning a silent `-1`, and `tunSpecJson` reports `throne_last_error()` when the spec comes back empty
* Adds five regression tests (15 total) covering the service-start ordering, the disabled-proxy spec, the mode refresh and the tun descriptor release
* The Log screen no longer throws on a kernel line: the FFI path stamped `receivedAt` as an ISO string while the channel path pushes milliseconds, so the timeline formatter failed on every pushed record; both paths now share one unit, and kernel ids start at their own offset instead of colliding with the channel ids
* A failed start no longer orphans a native instance: `_startCore` releases the handle `createInstance` already created when `start` throws, `KernelWorker.dispose()` closes the instance it still holds before closing the port, and a new instance replaces (and releases) the previous one
* `reloadService` only restarts a core that is actually running, so reloading from the Stopped state no longer boots the kernel behind the user's back, and concurrent `initialize()` / start calls are serialised
* `KernelService` stops emitting into a closed `StreamController` after `dispose()`, and the dashboard clears `startedAt` when the status is Stopped instead of keeping a stale uptime
* The channel/FFI routing predicate is `kernel.ffiMode` rather than `ThroneKernel.isAvailable`: the latter is true as soon as the library loads, so a failed `initialize()` used to leave the whole control plane calling into a kernel service that was never created
* `ProxyInstance` builds its `TrafficLooper` under a lock and stops it before the box closes, so a start/stop burst can no longer leave an orphan looper writing to a closed engine, and the last traffic sample still reaches the UI
* `VpnService.conn` is `@Volatile` and the previous descriptor is closed when the tunnel is re-established; the old fd stayed open on every reconnect
* `BaseService` keeps its callback ids in a `ConcurrentHashMap` (binder callbacks arrive on several threads), and `SagerConnection` decodes the state with a bounds check instead of indexing `State.values()`
* `SubscriptionRefresh.startWhenStopped` re-checks the user's intent before starting the successor, so a manual stop during a subscription reload is no longer overridden a second later
* `BboxBridge.scheduleRefresh` records a pending request instead of dropping it when one is already running (the tail of a burst used to be lost), `requestEgress(force)` upgrades a running probe to a forced one, and `BboxEgress.invalidate()` clears the cached answer rather than only its timestamp
* `BboxCommands.watchTestSession` cancels its collector when a session ends without any proxy tested, and the profile / proxy selection calls are awaitable, so `profiles.select` and `groups.select` reply once the selection has landed instead of before it starts
* `SagerDatabase` runs its queries on a bounded pool instead of `GlobalScope.launch`, and `ThroneBoxBridge.setConnectionsVisible` drops its cached frame when the screen is hidden

#### 3.2.18

* Hardens the FFI kernel boundary: all 423 `throne_*` exports recover from Go panics instead of aborting the process, and `Dart_InitializeApiDL` failures return an error rather than panicking across cgo
* Fixes the handle leak: wrapper objects release handles explicitly (`release()`), a shared `Finalizer` is the GC fallback, `Instance.close()` drops its own handle, and `throne_handle_stats()` exposes live/created/released counters with a leak warning
* Moves every FFI call into one long-lived isolate (`kernel_worker.dart`): no `Isolate.run` per operation, no repeated `dlopen`, and the UI isolate never opens `libthrone.so`
* Replaces the eight-call-per-second status poll with one `throne_status_snapshot()` crossing that creates no handle; Go pushes a `status` event to the message port. Three failed heartbeats mark the core as lost and trigger one automatic restart
* Startup and worker failures now surface in the UI (`startupError` and error events) instead of hanging on the loading view or being swallowed by `debugPrint`
* `config.build` is id-free on both sides: `BboxKernel.buildStartOptions()` takes no parameter and ignores stale arguments, with the native DB as the single source of truth (ADR 0001)
* CI adds a three-way symbol audit (Go exports / both C headers / Dart lookups), FFI regression tests, cgo preamble `-Werror` checks, a settings audit, coverage upload and job timeouts; generated bindings are excluded from analysis instead of blanket-waived
* Release publishing is idempotent, retries GitHub API 5xx three times, preserves signed APKs as artifacts on failure, supports `v*` tag pushes, and documents manual recovery in `docs/release-runbook.md`
* Adds `docs/adr/0001-ffi-boundary.md` declaring the conservative FFI boundary: Kotlin owns the data plane, FFI owns the control plane

#### 3.2.17

* Fixes the FFI startup failure `profile 0 is gone`: `config.build` no longer receives a guessed profile id from the Flutter preference store (which holds UI settings only), and the native bridge resolves the selected node from `DataStore.selectedProxy` instead of looking up id 0
* The profile lookup now tolerates stale ids and B-box's group-shaped profile card ids, falls back to the first stored node when a fresh install has none selected, and reports a clear "no profile selected" message instead of a platform exception
* The FFI dashboard events take their `selectedProfileId` from the channel wire, so the selected profile name stays correct across starts and reloads
* Adds a regression test that fails if a non-positive id is sent to `config.build` again

#### 3.2.16

* Dart now drives the kernel directly: a generated `dart:ffi` binding layer (`tools/bindgen`, Bettbox's shape) replaces the method channel for kernel control, with events flowing back over `Dart_PostCObject` ports and the Android duties (VPN fd, `protect` / `resolverProcess`) crossing a tiny JNI shim (`android/core/`)
* The core shares the app's process — the `:bg` process split is gone, so the Flutter engine, Kotlin and the Go kernel run together with no AIDL or cross-process hops
* The VPN fd reaches the kernel the way the architecture describes: `VpnService` establishes the tunnel from the kernel's own computed `TunOptions`, then feeds the fd back with `Core.startTun(fd, TunInterface)`; a pre-fed fd from `throne_start_tun` is honoured first
* The kernel operation surface (service start / stop / reload, clash mode, outbound selection, WARP registration, status and traffic) runs over the FFI path when the rebuilt core is present, with the channel kept as fallback; profiles, routes and settings stay on the channel until their storage moves
* The Go binding patch is purely additive (`buildScript/core-patch`), so CI builds the patched core from any Throne checkout without upstream write access; the unpatched AAR still builds, the shim probing for the bridge symbols before linking

#### 3.2.15

* Removes the retired preference UI layer: 16 `res/xml` preference screens, the 6 preference classes that only those screens inflated, the 3 support classes that existed to drive them, and the matching ProGuard keep rules — Flutter has been the only settings surface since 3.0.0
* Removes 12 dead Kotlin files (the old traffic chart, connection FAB, QR share dialog, undo snackbar, always-on / OEM-background / app-shortcut helpers, save-document contract, RecyclerView layout managers, and the JSON schema completion / validation engine) and trims three files that were only partly dead, keeping the live parts: `SchemaStore`'s two schema roots, `WindowInsetsListeners`' app-bar inset chain, and `JsonRelaxations` minus its validator hookup
* Drops two unused Dart libraries (`input_limits`, `iterable`) and demotes `flutter_localizations` from a direct dependency — `material_ui` ships its own `GlobalMaterialLocalizations`, so the SDK package is only a transitive one now
* The README now describes the status card as it actually renders (emoji badge with location / carrier) and the Log screen as FlClash's rebuilt log view; the JSON editor entry no longer claims schema checking or completion, which left with the engine

#### 3.2.14

* Borrowing Bettbox's pending-buffer pattern, a burst of log, Logcat or connection events now shares a single rebuild: the state is current as soon as each event lands, but the UI is told once the 300 ms window closes instead of once per event
* The log tail keeps a fixed window of 512 records (Bettbox's `maxLogLength`) however long the screen stays open, so a long-running service cannot grow the list without bound
* Polling now stops when nobody can read it: the automatic-selector's 3-second status poll and the status card's 1-second runtime clock are both gated on the app being in the foreground and the page not being covered

#### 3.2.13

* The Log screen is now FlClash's own log view: a single export action, the empty state, a scrollbar that names the record at the thumb, and a list that stops following the newest line as soon as you scroll away from it
* Each record is split into what it actually says and where it came from: the level, uptime counter and subsystem prefix (`INFO[0001] inbound/tun[tun-in]:`) are parsed off, so the message reads on its own with the subsystem (`inbound/tun · tun-in`) beneath it, and tapping the level chip filters by it
* Following FlClash, the Log screen no longer carries this fork's extra controls: the level-filter menu, pause toggle, clear, crash-log export, Logcat switch and connection-reset folding are gone. Logcat remains available to the core, but the screen no longer shows it

#### 3.2.12

* The backend-to-UI path now mirrors Bettbox's architecture: a single typed `BoxEventBus` (with sealed `BoxMessageEvent` / `SubscriptionReportEvent` / `IntentAvailableEvent` / `BrowserCompleteEvent`) replaces the four ad-hoc event controllers, and listeners subscribe to the slice they care about
* Every scattered `call('method.name', ...)` string invocation across the pages is folded into a semantic facade (`box_api.dart`), grouped by domain as extensions on `BoxController`, so method names are checked at compile time and parameter shapes live in one place
* The event streams stay cached (repeated reads yield the same broadcast stream, as the old controllers did), and closing the controller now releases every event stream instead of all but the subscription reports

#### 3.2.11

* The VPN service now restarts itself when the system reclaims it under memory pressure (`START_STICKY`), so the proxy reconnects instead of dropping silently; a manual stop still ends the service for good
* The app answers Android memory pressure (`onTrimMemory` / `onLowMemory`) by hinting the ART runtime and trimming the heap back to the OS — Bettbox's background-GC strategy on Android, leaving the Go core's own allocator untouched
* The Log screen's follow-newest control moves to the toolbar as a highlighted auto-scroll toggle, matching Bettbox's log view

#### 3.2.10

* The status card's bottom row no longer overflows on a narrow display with large text: Run time joins Location and Operator as an equally flexible column, so all three shrink (with ellipsis) instead of spilling past the card edge
* A two-letter country code is no longer repeated as text in the Location column — the badge's regional-indicator emoji already shows it, so the location only carries a full country name and the city
* The Xray VLESS form gains Chinese labels for its Reality/TLS fields (Fingerprint, Use system CA, Pinned cert SHA256, Short ID, Authority, SpiderX)

#### 3.2.9

* The Settings → Core → Logging "Log level" (and "Xray log level") now actually takes effect. The level was gated behind a process restart (`Apply.AppRestart`), but the core already re-reads `log_level` and rebuilds the config on every reload, so it only needed `Apply.Reload`; both choices now also re-apply to a running core the moment you pick a new level instead of waiting for a stop/start
* The dashboard's status card borrows Bettbox's IP-detection display: a regional-indicator emoji stands in for the flag, a `country · city` location and an `ASN · ISP/operator` carrier sit beside the address, and the bottom row is now Run time / Location / Operator. The probe tries `ipwho.is` first (it returns country name, region, city, ISP and ASN over HTTPS); the existing `ip.sb` and `ipinfo.io` endpoints stay as fallbacks, and the detail sheet shows the new fields when the source supplies them. The `country_flags` dependency leaves the bundle with the SVG flags it drew

#### 3.2.8

* A single imported node no longer becomes a configuration of its own: it joins the shared "Default" group (the tab Throne's empty table starts with), so hand-imported `ss://` / `vmess://` / `vless://` nodes accumulate in one tab instead of one tab each. The editor's name renames the node, not the group
* The configuration list's "+" gains a "New node" entry: pick a protocol and the typed editor opens on a fresh node of that type — the manual entry Throne's per-protocol editors provide — and the node lands in the selected configuration (or the first one)
* The typed editor now covers Xray VLESS (`xrayvless`), whose document carries `protocol` + `streamSettings` instead of `type` + `transport`: the form reads `settings.address`/`port`/`id`/`flow` and the Xray network (TCP / WebSocket / HTTPUpgrade / gRPC / XHTTP / XDrive) with its TLS and Reality blocks. Multiplex stays on the Node tuning screen
* The proxy menu gains "Clear test results" and "Clear traffic statistics" for a configuration: the former drops the stored latency measurements, the latter zeroes the running core's live counters and the table, both behind the same confirm as delete (from ThroneForAndroid's profile menu)
* The dashboard's "System HTTP proxy" card is "Network takeover" now, matching FlClash's current card registry; the card set otherwise maps one-to-one onto FlClash's (status, network speed, outbound mode, profile, proxy groups, memory, intranet IP)

#### 3.2.7

* Sync ThroneForAndroid's VPN allow-bypass: while the VPN is up, apps may bind sockets to the underlying network themselves — FCM needs this for its push channel. Exposed as an "Allow VPN bypass" switch under TUN; the bridge key is `vpnAllowBypass`, kept apart from the `allowBypass` key the FlClash UI already uses for "bypass private ranges"

#### 3.2.6

* The About page credits `giturass/B-box` in the app itself: its bridge and Flutter-module setup is the migration approach this port follows, and until now the thanks lived only in the README. The entry sits with Source code / Core / FlClash interface and links to the project; a test pins the line so it cannot be dropped silently

#### 3.2.5

* Reverts 3.2.4's packaging experiment: `useLegacyPackaging = false` stores every native library uncompressed inside the APK so it can be loaded in place, and libthrone.so alone is 82 MB — the download doubled to 120 MB per ABI for a disk saving the extracted copy mostly paid back anyway. Native libraries are deflated in the APK and extracted at install again; do not update to 3.2.4 on a metered connection, its size advantage over 3.2.3 is negative. Everything else in 3.2.4 stands (R8's precise keeps, the Twemoji removal, the font subset, the WebP artwork, the debug-only GC, Jetifier off)

#### 3.2.4

* R8 finally shrinks the app: the keep rules now cover only what is actually reflective — the outbound types `OutboundFactory` instantiates by name and the preference classes the `res/xml` screens inflate by tag — instead of the whole `io.nekohasekai.sagernet` and `moe.matsuri.nb4a` packages. R8 full mode turns on with them, and crash records keep line numbers now
* Twemoji leaves the bundle: the emoji font hook is never wired (no `emojiFont` reaches the app's widget tree, and the font picker never offered the family), so its 1.4 MB were dead weight. JetBrainsMono is subset to the Latin, punctuation and box-drawing glyphs the code, reports and terminal surfaces actually use — 267 KB down to 71 KB
* Launcher, monochrome and TV banner artwork is WebP now (the About page's hero art with it); together with the fonts this is roughly 1.9 MB out of the source tree and most of it out of every APK
* Native libraries load from the APK instead of being extracted to `/data` at install time, so a second copy of the Flutter engine and the Go core no longer sits on the device's disk
* The dashboard's release-memory button no longer runs a full GC on release builds (a perceptible pause that bought nothing); debug builds keep the call for the button's sake
* Jetifier is off: nothing ships `com.android.support` artifacts any more, and the rewrite taxed every build for nothing
* `docs/toolchain-upgrade.md` schedules the dependency-pin cleanup (AGP to 8.9 and the CameraX unpin, Kotlin to 2.2 and the deletion of `-Xskip-metadata-version-check` and the version `force` block) as batches U1–U3, with the AAR API scan staying as the permanent gate

#### 3.2.3

* The TV banner carries the new mark as well: the painting's range sits on the paper tone where the crown used to be, and the "Throne" wordmark is left exactly as it was, pixel for pixel
* The status-bar and quick-settings glyph follows it: a three-peak silhouette traced from the same painting, kept solid rather than painted because the system tints it, with the summits rounded so it still reads at 24dp

#### 3.2.2

* The app's mark is a watercolour range now: three peaks in ink and gold on cream paper, in place of the green crown. Every launcher density carries it — a rounded square where a plain bitmap is still expected, and an adaptive icon whose layers hold the same painting, the paper tone as the background and the range inset a little so no mask cuts it; the monochrome layer is a silhouette traced from the ink, so themed icons follow the new brand too
* The About page wears the same painting in its hero, cropped to the icon's square, so the picture there is the picture on the home screen

#### 3.2.1

* The About page wears the app's own icon: the throne's crown on the white plate the launcher draws, cut from the launcher's own artwork at its native resolution. The old B-box cube leaves the bundle with it
* "Hide from recent tasks" works again: the switch had been left with nothing reading it when the fragment UI retired, so the task stayed in recents however it was set. The Flutter host applies the flag on resume and the moment the switch is flipped — the value arrives through the configuration store, so there is no wait for the next launch — and it keeps its own reference to the task, because an excluded task drops out of `getAppTasks` and that reference is the only way back once the switch is turned off

#### 3.2.0

* The interface moves onto prism, the UI layer FlClash's dev branch rebuilt on (`bb47f2cc`, v0.9.3): the vendored v0.9.2 widget set is replaced by prism_ui 0.1.2 — iOS-style press feedback, text selection with its own edit menu and loupe, sheets that snap, banners, tabs, sliders, checkboxes and text fields, all drawn from one seed colour
* Pages are built on prism's scaffold: the bar, its search and its overflow menus come from `PrismScaffold`/`ScaffoldBar`, and a page that filters by a record's labels now owns the keyword strip itself
* Transient messages are prism banners instead of Material snackbars; a notice carries no action and lets presses through, so a "Copied" banner no longer sits between a tap and the page
* Theme: prism's `ThemeData` carries the app's colour scheme (including pure black and the elevated dark surfaces); `MaterialApp` keeps a Material theme derived from the same accent and every page body sits on a transparent Material, so the Material-based forms, dialogs and animations still work while prism widgets read prism's theme
* Kept from the fork: page transitions through prism's `showExtend`, the JSON editor and its schema engine, the QR view, the settings rows and the app glyph set; `ListItem.input` still shows the stored value on its row and the example as the dialog's hint
* Dropped packages nothing referenced any more: `qr` (prism's QR matrix replaces it), `emoji_regex` and `animations`
* Tests and the pixel oracle were updated to the new theme and widget tree: `flutter analyze --fatal-infos` is clean and all 241 tests pass

#### 3.1.4

* The remote link field and the rule editor's inputs no longer pull up the system's password keyboard: Flutter maps `enableSuggestions: false` to Android's `TYPE_TEXT_VARIATION_VISIBLE_PASSWORD` (several IMEs ignore the plain no-suggestions flag), so the system classified them as password boxes, switched to its secure keyboard and took the clipboard away. Ordinary fields now keep suggestions on and only disable autocorrect; genuinely secret inputs (the obscured ones) still opt out
* Applies to every non-secret input, not just those two: profile URL, routing profile name/URL/endpoint ids, rule name and every domain/keyword/CIDR/port/process row, subscription and group settings, WebDAV address and account, node tuning, request header editors, the terminal prompt and both code editors
* New `input_keyboard_test` pins the contract: a field that is not obscured may not disable suggestions or ask for the visible-password keyboard
* Every URL field asks for the ordinary text keyboard instead of the URL one: the remote link, the routing profile's remote URL, the WebDAV address, subscription URLs, the test/connectivity URLs, DNS server entries and the generic input dialog. The `/` and `.com` shortcut keys go away with it, but so does the URI-specific IME layout that some ROMs refuse to paste into

#### 3.1.3

* The home badge shows the exit's region as its vector flag again instead of the two-letter code, cropped to the animated clover; a code the flag set does not know still falls back to its text, and an unknown exit keeps the proxy glyph
* With the service stopped the card now reports the address the phone itself appears as: the egress probe skips the mixed inbound (nothing answers it while the core is down) and asks over the device's own connection, so the card no longer sits on "—" until the tunnel starts
* The tunnel answer and the direct answer keep separate caches and both are invalidated on start and stop, so the card cannot show the previous session's exit after a reconnect
* A direct answer skips the IP quality lookup — grading the phone's uplink says nothing about an exit — while the address, region and carrier still show
* Tapping the badge or a route change asks the bridge for a fresh probe instead of the 30-second cache, so switching networks while stopped updates the address immediately
* country_flags returns to the build for the flag set

#### 3.1.2

* The status badge and the IP card are back to their first version: the exit's country code on the clover and a tap that re-checks the IP, with no flag icon and none of the crop/rotation machinery behind it
* Editing a route rule no longer opens a white screen: the editor read reject_method (a scalar field) as a list, and the cast error kept the whole page from building, so a rule could not be edited or added
* country_flags leaves the build: its .si flag assets were 34 MB that nothing referenced any more

#### 3.1.1

* Log export works again: the redaction patterns used nested possessive quantifiers that the desktop JVM accepts but Android's ICU regex engine rejects while the class initializes, so "Export" crashed the app on every device (and the crash screen crashed again, restarting in a loop). Every pattern is now plain, compiled defensively one by one, and each redaction pass is contained: a rule that cannot compile or apply leaves the line alone instead of taking the export down
* Crash restarts are rate-limited: a crash raised by the startup path itself no longer restarts into the same crash forever — after two restarts inside a minute the app stays down and the record on disk is what gets reported
* The crash-report screen catches Throwable, not Exception, so an `ExceptionInInitializerError` (the type this bug raised) can no longer escape the screen that exists to report crashes
* A unit test now runs every pattern over realistic log lines and guards the redactor against possessive quantifiers

#### 3.1.0

* The hardening round ships here (its code rode the 3.0.13 build): the core log folds the sing-box lazy handshake's known-benign connection-reset errors behind a counting chip, a long single-line log line wraps inside its tile instead of overflowing it, tapping a record copies it
* Uncaught app-layer exceptions keep a durable seven-day record beside the rotating core.log, exported as one redacted file from the logs page
* CI gates: the Dart/Kotlin channel contract is audited on every push, the freshly built Flutter AAR is scanned for APIs the pinned kotlin-stdlib/coroutines do not provide, and `flutter analyze --fatal-infos` keeps the module at zero lint debt (167 stale infos cleared)
* The update integrity gate is a plain JVM surface with rejection tests; `docs/device-checklist.md` documents the pre-release device gate
* The README and design docs describe this distribution on its own terms; `docs/roadmap.md` carries the development plan

#### 3.0.13

* The home status card keeps its vector country flag upright while its crop follows the animated clover, filling the badge throughout a refresh
* Flag/code switching remains accessible during a lookup, unknown country codes offer a working retry, and the keyboard focus ring stays visible above the flag
* Includes the logcat main-thread blocking, stale-buffer and clear/cancellation fixes from 3.0.12, plus the IP-probe session and log-export fixes from 3.0.10–3.0.12
* Adds regression coverage for native probe cancellation, concurrent first requests, delayed session opening, late replies, animated flag clipping and focus visibility; logcat thread assertions now also accept the coroutine debug suffix used by Gradle CI

#### 3.0.12

* Closing an IP-probe session now cancels its in-flight lookups and releases their threads and tunnel connections instead of stranding them; a lookup that races the close reports a clean cancellation, and a call landing after the activity closed answers "cancelled" instead of a stale failure
* Backing out of a log-save dialog is neither an export nor a failure — the logs page stays silent; the export button disables while a save is in flight or the list is empty, and a failed save no longer loses the visible logs
* The logcat tail is rebuilt as a cancellable reader with a mutex-guarded, time-boxed clear and injectable process spawning, making its lifecycle unit-testable on the JVM

#### 3.0.11

* The status card's IP quality lookup no longer fails on a freshly read IP: the probe transport opens its native session before its first request, and the bridge answers a get for a session nobody opened by creating one instead of throwing "No probe session is open" — a quality-cache miss used to fail every quality source and spam that warning
* Closing a probe session now releases its executor threads and the connections pooled through the tunnel instead of leaving them to the garbage collector

#### 3.0.10

* Logcat clear no longer forks and waits for `logcat -c` on the main thread: the clear runs on the IO dispatcher, so tapping Clear cannot stall the interface while the child process runs
* A log export whose target stream cannot be opened now reports "导出失败" instead of confirming an export that wrote nothing

#### 3.0.9

* The status badge's vector flag fills the clover without letterboxing: country_flags paints the .si flag with BoxFit.cover in the 48x48 badge box and the clover clip trims the overflow; a widget-tree test now locks that vector path in
* Log export shows a confirmation ("已导出") or failure ("导出失败") message instead of being silent
* Logcat entries on Android 10+ preserve the tag (e.g., "ActivityManager: …") that the LEVEL/TAG threadtime format packed into one token
* Logcat clear destroys the running process so its buffered output does not refill the local queue with entries the system buffer was just asked to drop

#### 3.0.8

* The status badge's exit-country flag is now a vector (SVG) flag from the country_flags package instead of a regional-indicator emoji, rendering identically across platforms; it is still clipped to the clover badge and swaps to the country code on tap, with a long press to re-check the IP

#### 3.0.7

* The network-speed card formats the session total ("12.3 MB") instead of printing the raw byte count
* The status badge draws the exit's flag by default and swaps it for the country's abbreviation on tap; a long press still re-checks the IP
* The core page follows Throne's settings_core categories and gains the Xray section's VLESS preference, which picks the core per protocol transport at import time
* The app is Flrone wherever it names itself, and the Testing setting reads "测速" instead of "测速中"

#### 3.0.6

* The Tools page carries the settings entries themselves: General, Appearance, Inbound, TUN, Routing, DNS, Node presets, Testing, Subscriptions, Core, Access control and Backup are one tap away, with no Settings page in between
* A node's menu gains a Speed test submenu (download and upload, download, upload): it tests that node and opens the test panel, whose new Speed test mode row picks the direction for batch runs too
* The node's Edit opens the typed protocol editor, as Throne's does; the JSON document stays reachable as Edit as JSON
* A setting row shows the configured value instead of the example; the example is the dialog's hint and only stands in while nothing is configured
* The proxies page lands on the group that has nodes, and the test panel falls back to the first configuration for its scope

#### 3.0.5

* Settings follow Throne's own list: one Settings entry opens General, Appearance, Inbound, TUN, Routing, DNS, Node presets, Testing, Subscriptions, Core, Diagnostics and Backup directly, and WARP moves inside Routing

#### 3.0.4

* Finish the rename: the first-start prompts, the notification, battery, Wi-Fi and VPN explanations, the update dialogs and the import warnings now call the app flrone, and the suggested backup file name is `flrone-backup.json`

#### 3.0.3

* Rename the app to flrone and move the application id to `com.throneflclash`
* Fix the proxies screen: a latency test now reaches its card while the service is running, instead of only after a restart
* Fix the entry points the walk-through found: saving a group's settings failed silently, a new auto selector had no group and no name, the node JSON editor opened blank, the log page sat under the status bar, the About source link pointed at the upstream repository, and the stopped dashboard probed the mixed inbound every 30 seconds
* An empty backup now says "No backup to restore" instead of asking to restore zero profiles; a backup with no profiles says so too
* The access-control row toggles the app wherever it is tapped, and says why when the selection cannot be edited

#### 3.0.2

* Fix the proxies screen: a server can be picked and its latency measured before the service is started, instead of the two actions waiting for the VPN to be up

#### 3.0.1

* Fix group settings: saving a subscription group failed every time, opening the group could crash on the front/landing candidate list, the routing profile picker showed raw ids, and the update interval reset itself to 0
* Fix the entry points the retired interface left behind: notification actions, the VPN permission prompt, the quick enable/disable shortcuts and the update notification all open their screen again
* Restore `.thrbackup` files opened from a file manager or the share sheet, with the same scope and confirmation as a backup taken in the app
* Start the Wi-Fi permission walk-through when the warning notification is tapped while the app is already open
* Open files shared from other apps: the share stream is delivered as well as the open-with link, and a shared link, subscription or document lands in the importer

#### 3.0.0

* The ported Flutter interface completes the full-parity plan and the old Fragment UI retires: the VPN notification, app restarts and the always-on prompts land in the Flutter host, and the settings screens, protocol editors, JSON editor and their activities are gone
* Settings: the three-column diff closed — every registry key has a form control, grouped like the native screens
* Profiles: typed settings forms for 21 protocol types (Shadowsocks through WireGuard and the long tail), a raw JSON editor with schema validation, completion and formatting, and group settings covering every ProxyGroup field
* Connectivity: a batch test panel (progress, latency histogram, ranked results, speed-test live curve, sort/remove/connect), TV previous/next server switching
* Subscription: change reports surface as dialogs and snackbars; updates walk the Wi-Fi permission flow when a rule needs it
* Diagnostics: a logcat tab beside the core log, first-start prompts in the Flutter host
* Engine: the JSON schema engine (parse, validate, complete, format) ported to Dart with the generated sing-box schema bundled, covered by tests on every push

#### 2.1.0

* Add the B-box Flutter interface as the primary UI (FlClash 0.9.2 presentation over Throne's core); the old Fragment UI stays for one more series
* Route profiles: a rules editor (custom and simple address rules, endpoint preferred-by), the routeprofiles rule-set picker, official preset profiles by country, restore-default rules, and read-only built-in profiles
* Settings: the full Throne surface (inbound, TUN, DNS, routing, WARP, core, testing, presets, subscriptions, updates) with restore-defaults on every page and a restart only when a change needs one
* DNS fields offer the preset servers and the typed history; selecting a configuration now drives the proxies screen and hot-switches the running service
* The configuration document is the group's node list; DNS, routing rules and log settings are app settings, as in Throne
* Close the audited review leftovers: package-name validation on clipboard imports, redacted log exports, off-main-thread app scans and connection closing, safe file pickers, single-delivery intents, and repository-wide LF line endings
* Establish the parity gap audit (openspec/changes/bbox-full-parity) with two diagnostics: the settings three-column diff and the AAR API reference scanner

#### 2.0.4

* Add DNS settings to routing profiles **1**
* Add enable/disable toggle for route rules
* Extend the Multiplex preset and allow custom per-profile Multiplex settings **2**
* Update Xray and add XDRIVE transport **3**
* Share WebDAV backups with Throne desktop **4**
* Add Resolve domain to the profile menu and resolve through the core
* Improve performance with large profile lists, search, subscriptions and logs
* Make cloning a remote routing profile create a local copy **5**
* Move Speed test current connection to the stats bar's long-press menu
* Update sing-box
* Fix rule-set list crash on older devices
* Fix subscription updates failing while disconnected in Proxy mode
* Fix AmneziaWG on devices with UDP GSO
* Fix status bar exit country differing from the IP & country test
* Fixes and Improvements

**1**:
A routing profile can use its own remote and direct DNS servers instead of the ones in Settings › DNS.

**2**:
Multiplex in a profile is now Keep default, On, Off or Custom. Custom gives the profile its own mode (max streams or max connections), padding and TCP Brutal speeds. Xray Multiplex adds max connections, XUDP concurrency and UDP/443 handling.

**3**:
For security reasons, XDRIVE profiles have no share link; import the server's JSON configuration instead.

**4**:
WebDAV backups now use the same backup list as Throne desktop, so backups from all your devices show up together with their device, platform, app version and contents. Backups can be deleted from the list, downloads are checked against it, and each device can be given a name in WebDAV settings.

**5**:
Every update of a remote routing profile replaces its rules, so edits made to it are lost. Its clone is a local copy that is never updated and keeps your edits.

#### 2.0.3

* Add multi-group Auto Selector **1**
* Add input validation to editors and imports **2**
* Add live graphs
* Add core performance profiling in Settings › Diagnostics
* Add log filter
* Add TLS and HTTP version settings for subscriptions
* Add per-subscription update interval
* Add persistent group sorting
* Add TLS fragment options to route rules
* Add cipher suites and the unsafe fingerprint
* Add AmneziaWG QUIC signature generator
* Allow customizing the exit country lookup **3**
* Keep route rules attached to subscription profiles after updates
* Remove Xray forced deprecations
* Fix Auto Selector with Xray profiles
* Fix subscription auto-update after reboot
* Fix subscription URLs with credentials
* Fix TUIC and Hysteria2 link import
* Fix dashboard on older WebView versions
* Fix WireGuard startup memory usage
* Fixes and Improvements

**1**:
An Auto Selector can now track several groups at once.

**2**:
Editors now point out invalid fields, and imports report what was skipped. Extra Core, Chain and Auto Selector profiles are no longer imported.

**3**:
The exit country lookup can be turned off or switched to another service in Settings › Testing.

#### 2.0.2

* Add sing-box dashboard, bundled and enabled by default **1**
* Add automatic Xray geo asset download (geoip.dat / geosite.dat)
* Add subscription info card to subscription groups
* Add include/exclude name filters to subscriptions
* Add network type (Wi-Fi / mobile data) and metered network conditions to route rules
* Add package name regex and "Unknown apps" to route rules
* Add exit IP and country to the status bar
* Add ECH support for Xray and `ech=` share links
* Add certificate SHA-256 pinning
* Allow connecting without rule-sets that could not be downloaded **2**
* Allow editing the running profile
* Allow changing the DNS inbound port
* Make the system HTTP proxy optional and off by default **3**
* Enforce go Tun stack **4**
* Skip unsupported nodes on import
* Fix URL test with Xray balancer configs
* Fix log level setting being ignored
* Fix ECH DNS loop
* Fix XHTTP/TLS share link import
* Fix IPv6 FakeIP range
* Log URL test errors
* Use a monochrome notification icon
* Fixes and Improvements

**1**:
The in-app Clash panel is replaced by the official sing-box dashboard, served by the core's sing-box API (Settings › Core). It ships with the app and opens from the side menu while connected.

**2**:
When a connection fails because remote rule-sets cannot be downloaded, Throne offers to connect without them. They are then downloaded through the proxy and kept for later connections.

**3**:
The local mixed inbound used to be set as the VPN's system HTTP proxy automatically. It is now a separate switch in Inbound settings, off by default, and unavailable while inbound authorization is on.

**4**:
As on desktop, the go Tun stack of sing-box replaces the system/gVisor stacks, giving better performance and fewer compatibility issues.

#### 2.0.1

* Fixed DNS issues and updated the Throne kernel. (Thanks @Mahdi-zarei)
* Completed i18n.
* Fixed some UI issues.

#### 2.0.0

**ThroneForAndroid v2.0.0 — A New Chapter 🚀**

We are thrilled to announce **v2.0.0**, a milestone release that brings a fundamental architectural shift and deep convergence with the **Throne Desktop** ecosystem.

By transitioning to the unified `throneproj/sing-box` core, this version addresses long-standing legacy limitations, resolves numerous open feature requests, and paves the way for seamless cross-platform feature parity.

**🌟 What's New & Major Highlights**

**1. Architectural Evolution: Core Convergence**
* **Unified Core Logic:** Ported core features directly from Throne Desktop, including embedded Xray support, native speed testing (`urlTest`), and advanced protocol routing.
* **Streamlined Migration:** Re-implemented data nodes and parsing logic to align with Throne Desktop, paving the way for smooth profile import/export between devices.

**2. Cleaner Architecture & Feature Deprecations**
* **Plugin System Removal:** Legacy NekoBox plugins have been officially deprecated and removed. With our comprehensive built-in core capabilities, external plugins are no longer necessary, drastically reducing maintenance overhead and improving security.

**3. Android-Native Enhancements**
* Maintained Android-exclusive workflow essentials such as **Per-App Proxy / Bypass Rules**.
* Preserved the intuitive mobile UI while running a desktop-grade networking engine under the hood.

**⚠️ Important Breaking Changes & Migration Notes**

* **New Signing Key & Package Conflict:** Starting with v2.0.0, release APKs are signed with a new signing key to mark a clean separation from pre-v2 builds. Since the package name remains `com.nb4a.throne`, installing v2.0.0 directly over a pre-v2 release will trigger a signature conflict error. **You must uninstall the older release before installing v2.0.0.**
* **Dual Installation & Migration Tip:** If you need to keep your old configuration accessible side-by-side during the migration, the legacy preview debug builds do **not** conflict with the new release key. You can download the last legacy debug APK from [GitHub Actions Run #34730820603](https://github.com/throneproj/ThroneForAndroid/actions/runs/34730820603) to run both versions simultaneously and export your profile details.
* **Config Reset:** Due to sweeping changes in config parsing and node structures, legacy local configurations will not auto-migrate. Please re-import your subscription/profiles upon upgrading.
* **Network Stack Recommendation:** System stack (LWIP/System) is currently undergoing refinement. We strongly recommend using **`gvisor`** as your primary TUN network stack in this release for optimal stability.

**Acknowledgments**

A massive thank you to all contributors and community members for testing, reporting issues, and helping us shape the future of **ThroneForAndroid**!

#### 1.6.4

* 手动颜色主题加入了纯白/暗夜模式，并兼容OLED开关开启纯黑版本
* 主题修改即时生效
* 支持订阅并发更新
* 合并了Own v2.6.0中IPv6等多项修复性改进

#### 1.6.3

* 增加了`OLED暗色模式`
* **尝试**吸纳了[OwnBox v2.5.0](https://github.com/Own716/OwnBoxForAndroid)中对Snell、TLS分片、Hysteria等多项修复性改进

T4A更新至此，已经积累了大量改动。为了确保不因为配置残留导致的异常，本次更新上移了软件版本号。
这意味着：
* 更新后你的订阅和规则会丢失，请**提前导出备份文件**！
* 退回老版本必须卸载重装。

#### 1.6.2

* 修复了关于页URL问题

#### 1.6.1

* **加入了`XHTTP`支持**
* 加入了`自定义图标`功能 **1**
* 修复了切换UI有概率闪退的bug
* 调整了UI细节
* 调整了副版本命名格式：`pc[当前对齐的Throne版本号]-[基于此第几次修改]`

**1**:
受限于Android应用规范，图标替换以创建快捷方式的方式实现。

#### 1.5.11

* 改进了`授权协议`的UI
* 此release标志着新Action工作流运行成功

#### 1.5.10

* 修复了`链式代理`相关的节点切换导致的闪退问题
* 修复了关于页的UI逻辑问题
* 规范LICENSE为`GPL v3.0`正文本身
* 完善了日志记录

🎉ThroneForAndroid（T4A）已正式转移至 `throneproj` 组织名下！ 🚀

即日起，T4A 将作为 Throne 生态的官方 Android 客户端 开展后续迭代。我们将与桌面端进一步紧密协同，持续推进跨平台功能对齐与优化，为大家带来更加统一、丝滑的使用体验。特别感谢 Throne 开发组与社区每一位小伙伴的支持！

#### 1.5.9

* 同步了Throne v1.2.4的`URL 测速`解决方案
* 移除了TCPing和ICMPing代码残留

#### 1.5.8

* 修复了路由资源更新toast不显示的问题
* 改进了OpenSpec执行效率

#### 1.5.7

* 新增了WireGuard协议支持

#### 1.5.6

* 优化了 `扫描二维码` 页面布局，加入了从相册导入的功能。

#### 1.5.2

* **尝试**修复了数据/WiFi切换导致的界面卡顿问题

#### 1.5.1

* 增强了日志记录，方便后继debug
* 完善了singbox内核CI/CD构建

#### 1.5.0

* 备份工具加入了**从Throne电脑版导入**选项，初步兼容Throne v1.2.3的`.thrbackup`格式
* 优化了默认的`屏蔽 QUIC`规则，使其更精确
* 修复了备份页的文字UI细节

#### 1.4.12

* 更新内核到singbox v1.13.16，对齐Throne v1.2.3

#### 1.4.11

* 优化了代码，缓解了订阅自动更新失败的问题
* 进一步清理了移植官核的残留冲突代码
* **尝试**增强了长时间使用的稳定性

#### 1.4.9

* 重构了`URL Test`相关代码，改善了部分订阅中的异常问题。

#### 1.4.8

* 改进了关于`URL Test`的日志保留
* 进一步优化了`URL Test`实现
* **尝试**修复有些订阅会更新失败问题

#### 1.4.7

优化了HTTP代理逻辑，向Throne对齐：
* `禁用混合入栈`就是纯TUN
* 关闭`禁用混合入栈`时就是`127.0.0.1`可连接的
* 允许用户自行设置账密

#### 1.4.6

* 修复了`日志级别`失控的问题

#### 1.4.5

* 解决了`URL Test`闪退的问题

#### 1.4.3

Throne for Android（T4A）从今日起使用sing-box官方内核！

* **大量重构**了内核接驳代码，切换到了Throne同款的sing-box v1.13.15
* 解决了原neko魔改内核导致的dns路由泄露问题
* **暂时**移除了官核没有的并发拨号功能
* **疑似**加入了双网络加速功能
* sniff方式同步sing-box最新版：`探测结果用于目标地址`已废弃
* 路由规则兼容Throne系命名（如`geosite-cn`）
* 简化版本号命名方式

#### 1.4.2-m20-16

* 为预览版提示加入`不再显示`功能

#### 1.4.2-m20-15

* 重构了订阅解析，支持sing-box系订阅加载 **1**
* 调整了默认UA，默认请求Singbox系订阅

**1**:
由于个人订阅节点种类有限，此次改动在一大半的节点种类上尚未经过测试，有bug请及时反馈！

#### 1.4.2-m20-14

* **加入了`禁用混合入站`功能**，Throne同款
* 修复了版本更新检查异常
* 疑似修复了订阅自动更新失效 **1**
* 修复了按键导航栏在某些取色下会不恰当变黑的问题

**1**:
长期稳定性需要大家众测一下，如果稳定没问题请在下方点点赞，谢谢！

#### 1.4.2-m20-10

* 重构HTTP后端，兼容HTTP/2节点

#### 1.4.2-mod-20

本分支正式以Throne for Android命名！

* 同步了Throne的名字和logo
* 合入上游1.4.2-mod-20的UI改进
* 移除了关于页非必要的内容

#### 1.4.2-m20-9

* 调整版本号格式，方便独立feat迭代
* 修复了“路由”和“规则”页在启用SagerNet底栏时挡住最下方内容的问题

#### 1.4.2-mod-19

* 加入了Android 12+的系统主题色同步功能
* 合并上游rules解决方案（2026.07.26）
