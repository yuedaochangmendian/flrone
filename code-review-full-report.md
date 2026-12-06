# Flrone 全项目代码审查 — 总报告

Repo `E:/hu/work/flrone` · HEAD `1dde4b12` · 2026-12-06 · Skill `code-review-skill` · **8 个只读子代理**按代码域并行审查（未改动任何源码）。
排除生成/构建产物（schema JSON、`*.freezed.dart`、`build/`）；Prism(`flutter/lib/ui`) 为 vendored 上游，仅审入口与本地补丁面。

## 分块结果
| 模块 | 范围 | 🔴 | 🟡 | 🟢 | 其他 | 报告 |
|---|---|---|---|---|---|---|
| Go 桥 | `buildScript/core-patch/**` | 0 | 10 | 7 | — | [go-bridge.md](</E:/dsh/reviews/full/go-bridge.md>) |
| Dart 核心 | `flutter/lib` core/services/data | 0 | — | — | 共 13 | [dart-core.md](</E:/dsh/reviews/full/dart-core.md>) |
| Dart 页面 | `flutter/lib/pages/**` | 0 | 2 | 7 | 💡2 📚2 🎉3 | [dart-pages.md](</E:/dsh/reviews/full/dart-pages.md>) |
| Dart 组件/UI | `components/**`,`ui/**`(入口) | 0 | 2 | 12 | 💡3 📚1 🎉2 | [dart-ui.md](</E:/dsh/reviews/full/dart-ui.md>) |
| Kotlin 桥 | `io/flrone/**` | 0 | — | — | 共 20 | [kotlin-bridge.md](</E:/dsh/reviews/full/kotlin-bridge.md>) |
| Kotlin 宿主 | `io/nekohasekai`,`moe/matsuri` | **1** | 11 | 9 | 💡2 📚1 | [kotlin-throne.md](</E:/dsh/reviews/full/kotlin-throne.md>) |
| 构建系统 | `buildScript`,`buildSrc`,`tools` | **1** | 16 | 14 | — | [build-system.md](</E:/dsh/reviews/full/build-system.md>) |
| 测试 | `app/src/test`,`flutter/test` | 0 | 9 | 6 | 💡1 🎉2 | [tests.md](</E:/dsh/reviews/full/tests.md>) |

**合计：2 🔴 / ≈60 🟡 / ≈60 🟢。** 无大范围架构问题；多数是“安全网/边界/资源”层面的加固点。

## 🔴 阻断项（发版前必修）
1. **`buildScript/local-stable.sh:66` — 可能发布旧二进制。** `lite="$(ls .../*-lite-*.apk | head -1)"`：`app/build/outputs/apk/oss/release/` 从不清空，AGP 文件名含 `versionName`，同线再次发版会取到**旧版本** lite APK，直接 `cp` 到 `dist/` 发布且无签名/版本/包名校验（full 才走 `release_assets.py`）。**修**：按当前 versionName 精确 glob 并校验 signer/versionCode/package；发布前清空输出目录。
2. **`app/src/main/java/io/nekohasekai/sagernet/utils/NetworkListenerCore.kt:74` — actor 被永久取消。** `check(listeners.isNotEmpty())` 在共享 actor 循环内抛出，无监听器的 `Get` 会取消进程级单例 `GlobalScope.actor`，此后所有网络监听 `start/get` 静默失败不可恢复。**修**：Actor 内不抛，返回错误消息；缺失监听器走 `reply` 而非异常。

## 🟡 跨模块高频主题（按风险归类，建议同批修）
### A. 数据/凭据泄漏
- `flutter/lib/services/subscription_transport.dart:257` 跨域重定向只丢 `authorization`，仍转发 `cookie/x-api-key/x-hwid/x-device-*`；`:223,287` `finalUrl` 保留 `user:pass@`。
- `io/nekohasekai/.../CrashStore.kt:66` `read(name)` 无包含校验，bridge 直传 → `../../databases/…` 读任意 app 文件。
- `FlroneEgress.kt:120` / `connectivity_checker.dart:1461` 明文 `http://ip-api.com` 与 `http://91.108.56.100/`，出口 IP/设备信息明文外发。
- `SubscriptionFetch.kt:86` + `Nets.kt:220` 重定向把 `x-hwid` 等头带到明文跳转目标。
### B. 内存 / 解压炸弹 (OOM)
- `subscription_transport.dart:351`、`SubscriptionCompression.kt:24`、Go `profile_import_body` 128MiB：先整段解压/复制再校验上限 → gzip 炸弹峰值数百 MB。需**限流式 inflate + 提前判长度**。
- `FlronePlatformBridge.kt:1367` `backup.container` 整块 base64 无上限；`FlroneEgress.dnsPool` 无界线程。
### C. 状态/错误处理
- 异步按钮缺 `try/finally`：`pages/configuration_panel.dart:66`、`pages/access_page.dart:158` → 抛错时转圈/禁用卡死。
- `code_editor.dart:163` 补全用“当前 caret + 旧 before/after” → 可能删改无关配置文本；`buildTextSpan` 每键重解析（≤400k）。
- Go `bridge_calls.go:84` 全局单 err 串+`clearErr` → 并发 crossing 互相吞错；`action.go:194` JSON fallback 未转义。
- `UpdateManager.kt:50` `busy` 不含 `Installing` → 丢 offer/二次安装；`VpnPermission.kt:61`+`VpnConsentGate.kt:69` 超时完成“当前”而非超时请求。
### D. 并发/锁
- Go `document_lock.go:78` `release()` 无条件删锁 → 可能删新持有者锁，两写者并发（`route_actions` 依赖它）；`main.go:67` 看门狗裸 `panic` 绕过 `sysdns.Release()`。
- `SmartAutoStop.kt:110` 规则在但 ips 暂空时 `shouldStop=false` → 误恢复 smart-stop（未接线，潜在）。
- `BaseService.reloadNative()` 协程未跟踪、停止不可取消 → core 重启竞态。
### E. 构建/可复现
- drift 三连：`local-inputs.sh:56` pin `michongs.2` vs `apply-core-patch.sh:144` `michongs.4`；`gen_michongs_schema.py:474` 把本机绝对路径写进**已提交**的 `sing-box.michongs.report.json`；`dashboard_slim.py:48` 无 `encoding/newline` → APK 字节随平台变。
- `Helpers.kt:296` ABI 分支恒 arm64、fdroid ABI 过滤假象、`isShrinkResources` 依赖 `as? AbstractAppExtension` 可能静默不 shrink；`publish_release.sh` 重试非幂等、资产未校验、`dist` 不清。
### F. 测试保真度
- 10 个 Kotlin 测试读**生产源码文本**断言；`RefreshDebouncerTest` 无界 `await()` 会**挂起**而非失败；`UrlSafetyTest` 的 DNS/SSRF 分支零可执行覆盖；`ImportSurfaceManifestTest` 用 `substringAfter/Before` 无存在校验；Dart 真实 `Future.delayed(5ms)` flaky。

## 建议修复顺序
1. **P0**：2 个 🔴（发布旧 APK、actor 取消）。
2. **P1 安全**：重定向头/`userinfo` 泄漏、`CrashStore` 路径穿越、明文明文出口探测、解压炸弹 OOM。
3. **P2 可靠性**：try/finally、UpdateManager/同意门/锁/err 通道/看门狗 shim、SmartAutoStop、reloadNative 生命周期。
4. **P3 构建可复现**：drift 三连、发布校验、ABI/NDK/shrink。
5. **P4 测试**：源码文本断言改行为断言、去 flaky/无界 await、补 UrlSafety DNS 分支。

## 亮点（Praise 汇总）
`SecureBox`(Keystore AES/GCM)、`SubscriptionTransportPolicy`/`ImportedRemoteUrl`/`UrlSafety`/`UpdateVerifier` 的 fail-closed SSRF/签名威胁模型与测试、`DocumentAtomicWrite`+`SelectionDocumentLock`(ATOM-2)、`route_store` fsync→rename 原子写、`qjson` 字节级 parity、`theme_contrast_test` 4.5:1 扫描——是本项目最扎实的部分。

## 结论
💬 **整体 Comment，2 个 🔴 需在下次 tagged release 前修复**；其余按 P1–P4 分批清理。分块细节见上表各报告。