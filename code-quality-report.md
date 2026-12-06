# Code Quality / OWASP Top 10 Audit — Flrone

Scope: `flutter/lib` (Dart), `app/src/main/java` (Kotlin), `buildScript/core-patch` (Go bridge). Client-only Android sing-box client.
Method: static pattern scan + targeted review (adapted from code-quality-tool-pro).

| OWASP | Result | Evidence | Severity |
|---|---|---|---|
| A01 权限失效 | n/a | No server/roles; all data is local per-user. | — |
| A02 加密失败 | pass (note) | TLS for real traffic; `rc4-md5` only appears as a Shadowsocks cipher *label* (`StoredProfile.kt`, `protocol_form_page.dart`), not code. Cleartext denied by default: `res/xml/network_security_config.xml` `base-config cleartextTrafficPermitted=false`, single exception `ip-api.com` (no credentials). | low note |
| A03 注入 | pass | `ProcessBuilder`/`Runtime.exec` only in `FlroneLogcat`, `LogExport`, memory GC with fixed args — no user-input concatenation; no `eval`/`exec` of user text. | — |
| A04 不安全设计 | pass | Import/URL validation present; typed forms validate; save gate in Go normalizer. | — |
| A05 配置错误 | pass | `networkSecurityConfig` set, cleartext denied by default, release not debuggable; no `allow_origin:*`. | — |
| A06 脆弱组件 | not checked | No wired audit: run `flutter pub outdated` + Gradle OWASP dependency-check. | — |
| A07 认证失败 | n/a | No accounts. | — |
| A08 数据完整性 | pass | APK update verified: SHA-256 + package identity + signer pin (`UpdateVerifier`); config import lenient but validated on save. | — |
| A09 日志监控 | pass | `LogRedactor` redacts secrets; no secret/token logging found in scan. | — |
| A10 SSRF | pass | Imported-URL guards block loopback/LAN/link-local/metadata (`ImportedRemoteUrl.kt`, `route/UrlSafety.kt`, `SubscriptionTransportPolicy.kt`). | — |

## Notes / low-severity
- **Plaintext reachability probe**: `flutter/lib/services/connectivity_checker.dart:1466` uses `http://91.108.56.100/` (raw connectivity test, no data). Dart `HttpClient` is not covered by Android `network_security_config`; consider switching the probe to `https://`/TLS or a harmless data-free endpoint.
- **ip-api.com over HTTP** is an intentional, credential-free exception (`FlroneEgress.kt`, `network_security_config.xml`); acceptable, documented.
- **A06 dependency audit** not run (no tool wired) — add to CI (`flutter pub outdated`, Gradle `dependencyCheckAnalyze`).

## Verdict
No critical/high findings. 1 low (plaintext connectivity probe) + 1 not-checked (dependency audit).

PASS