# Security Check — Flrone

Scope: `E:/hu/work/flrone` (client-only Android VPN app: Flutter UI + Kotlin host + Go `libthrone.so` kernel; no app backend).
Secret scanner: `skills/security-check/scripts/secret_scan.py` (7 hits, all test/build tooling).

| # | Check | Result | Severity | Evidence | Fix |
|---|---|---|---|---|---|
| 1 | Secrets in the app | No shipped secret; 7 scanner hits are test fixtures / tooling | low | `app/src/test/.../SecureBoxTest.kt:128` (test password); `buildScript/core-patch/core/mobile/profile_import_juicity_test.go:86/143/144/365` (test private-key fixtures); `buildSrc/.../Helpers.kt:234,236` are variable refs (`storePassword = storePass` from env/props), not literals. No tracked keystore (`.jks/.keystore/.p12/.pem/.key` = none). | Keep signing material in `SIGNING_*` secrets / `LOCAL_SIGNING_*`; never commit keystore/pass. Test fixtures are fine but keep out of release. |
| 2 | Data rules | N/A | — | No app-owned cloud DB; node/profile data is local (sqlite/files). | If a sync/backup backend is added, enforce per-user row rules. |
| 3 | Server functions | N/A | — | No app server functions; kernel runs on-device. | n/a |
| 4 | Purchases | N/A | — | No billing/IAP code (`BillingClient`/`in_app_purchase` absent in `flutter/lib`, `app/src/main/java`). Free app — no unlockable features. | n/a |
| 5 | AI features | N/A | — | No AI/LLM feature sending user text. | n/a |
| 6 | Abuse / attestation | N/A | — | No paid third-party API/server to protect; no Play Integrity/DeviceCheck usage. | If a paid backend is added, add Play Integrity + per-user caps. |
| 7 | What leaves the phone | Review needed | medium | Endpoints observed in source (mix of app calls and rule/test targets): `github.com` (update check), `api.ipapi.is`, `api.ipquery.io`, `ip-api.com`, `iplocate.io`, `ident.me`, `proxycheck.io`, `perfops.byte-test.com` (egress/IP quality & speed test), `geolocation.onetrust.com`, `gspe1-ssl.ls.apple.com`; plus many rule/test targets (youtube/netflix/bilibili/…). | Ensure the privacy policy lists the app's own endpoints (github, IP-info providers, speed-test host); rule/test targets are not contacted by the app itself. |
| 8 | Dependencies | not checked | — | Repo has no wired audit command (Flutter/Gradle). | Run `flutter pub outdated` + Gradle OWASP dependency-check; add to CI. |

Notes:
- Check 1 scanner hits are non-shipping (unit-test fixtures and env-based signing refs); no hardcoded credential in shipped code.
- Check 7 needs a privacy-policy cross-check; the IP-info providers (`ipapi.is`, `ipquery.io`, `ip-api.com`, `iplocate.io`, `ident.me`, `proxycheck.io`) and `github.com` update host are the app's real outbound calls.
- Check 8 dependency audit not run (no tool configured / offline); not a finding.

PASS