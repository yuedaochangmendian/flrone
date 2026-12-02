# Flrone（原 throne-flclash-ui）

Flrone 是 sing-box 内核的 Android GUI：Throne 引擎 + Flutter/Prism UI，Kotlin 宿主负责桥接与平台能力。仓库 `https://github.com/yuedaochangmendian/flrone`，本地工作目录 `E:\hu\work\flrone`，包名 `com.throneflclash`。全仓库 UTF-8 / LF（`.gitattributes` 强制 `eol=lf`），不要写入 CRLF。

## 架构与数据所有权

- 模块：`:app`（Kotlin 宿主/桥接，`io.nekohasekai.sagernet` + `io.flrone.*`）、`:core`（JNI/`libcore.so`）、`:model`（纯 Kotlin 模型）、`flutter/`（预编译 AAR `io.flrone.ui:flutter_release:1.0`，被 gitignore；Dart 改动后必须重建 AAR）。依赖方向见 `docs/architecture.md`。
- 内核：`THRONE_CORE_REF`（`nb4a.properties`）钉上游 throneproj/Throne 提交；patch 在 `buildScript/core-patch/`；内核侧日志噪音不在本仓库修；热路径 Go，不引入 Rust（ADR 0007）。
- 数据单写者（ADR 0005/0006）：无 Room，每份数据一个文件、一个写者。Dart 独占 `documents/profiles.json`（`ProfileStore`；Kotlin 只读 `DartProfileStore`，写走 `DartProfileWriter.applyDocument`）与 `documents/profile_selection.json`；Kotlin `SettingsJsonStore` 独占 `settings.json` / `markers.json`；Go 独占 `documents/route_*.json`（含 `global_route_rules.json`）。`.thrbackup` 恢复仍是支持路径。
- 跨语言数据面：Go action bus（`profileImport`/`Normalize`/`Validate`/`Export`/`NewOutbound`/`Migrate`/`Merge`、`configBuild`、`autoSelector*` 等）+ `profiles.platform` ops。新增/改名 op 必须同步 Dart/Kotlin/Go 两端，并跑 `action_contract` / `platform_duty_audit`。
- 规则集目录：`srslist.h` 由 `tools/local-build/gen_srslist.py` 从 bett-rules 固定提交经 blob-less partial clone 生成（无 API token；**仅 bett-rules，2,290 条**）；CI/local-inputs 生成后跑 `check_routeprofiles.py`（精确条数 2,290）。内置 profile 模板在 `buildScript/routeprofiles/templates/`（1 个 Flrone 自编模板，只引用 bett tag）；广告拦截也改用 bett `category-ads-all`。运行时 `RouteRepo.ensureCatalog` 用 `seedIfChanged` 覆盖旧 `filesDir` 副本，不能退回 `seedIfMissing`。
- 首次启动默认（2026-12-01）：`documents/global_route_rules.json` 缺失时 Go `route_defaults.go` 返回 6 条默认规则（DNS、私有 IP、私有域名、FakeDNS 所需的 resolve、AI、China；路由页可见可编辑，文件存在但 rows 为空则保持空，不回填）。FakeDNS 默认开；DNS 对象默认开（`dns-direct`/`dns-remote`/`udp-dns`/`fakeip`，国内走 UDP AliDNS、远端 Google DoH、final direct、4096/2s 缓存、持久化、预置 ali/google hosts）；TUN/端口默认对齐模板（/30+/126、mixed 7890、API 9090）；已有 settings 与已有规则文档优先。
- 关键目录：`app/src/main/java/io/flrone/`（桥接与宿主）、`flutter/lib/`（UI/服务/数据层；`flutter/lib/ui/` 为 vendored Prism）、`buildScript/core-patch/`（内核覆盖）、`tools/diagnostics/`（契约审计）、`tools/local-build/`（构建发版）、`docs/adr/`。

## 当前状态（2026-11-30）

- `main` 已包含 `701d23ea`（结构整治：选择文档单写者守卫 + 跨 isolate 排他锁、备份恢复跨文档原子回滚且含 UI 文档、构建/发布门禁补齐、Go 协议注册表收敛、非 vendored import 环清零、应用外壳拆到 `lib/app.dart`、`box_api` 按域拆 part、bridge UI 文档存储抽到 `FlroneUiStore`、`BoxController`（2,570 → 1,929 行）已拆出 `ConnectionsFeed` / `BoxLogBuffer` / `SelectionRestore` / `SubscriptionRunState` / `BoxCatalogState` / `AutoApplyController` / `LanState` / `VisibilityOwners` / `TrafficHistory` / `ProfileStatsCache` / `BulkDecoder` / `BoxNotifications`（revision、per-aspect 通知、批处理、后台延迟）/ `BoxLifecycle`（内核事件订阅、attach/预热重试/重连、UI 可见性上报），`KernelService` 的 A15 记录层抽到 `AppliedConfigRecord`；代理显示设置复用底栏 `FloatingNavigationBar` 的 label-only 模式，并移除标签页/列表样式切换）；pre.9 之后本地 `main` 另含 `PreparedSelectionProjector`（配置准备后的选择投影）与 `backup_write.dart` 的同库 part 拆分（`backup_write/{create,restore,routes,staging}.dart`），全量门禁 1509 个 Flutter 测试 / 568 个 JVM 测试通过；UI 审查四批修复（根导航对话框 / TV 自动 remoteFocus、banner 与表单错误 live region、48dp 点击目标、对话框关闭后 bar 重绘、主题 4.5:1 对比度、圆角/等宽字号 token、Proxies/代理卡/设置/备份/外观窄订阅）；FlClash 快捷操作预置（「私有/国内分流」+ 屏蔽 QUIC / 防止代理回环 / 局域网直连，插入策略规则之前）；首页出口卡按 Bettbox 重排（ip-api 本地化主源 + freeipapi 位置备用、CN→TW/HK/MO 归一化、`国家 · 城市` 位置行、内置 Twemoji 旗帜字体；组织型 ipwho/geojs/ip.sb 仅手动选择（选中时国家/城市由 ip-api 边缘位置覆盖）；同一 IP 不自动重查质量、仅手动刷新强制重查；保留多源竞速与路由缓存）；批次 3 结构收敛（Riverpod 双桥合并、BoxController seam、连通性探针表驱动、更新下载 `Range`/`If-Range` 断点续传并跨重启保留一周）；v4.18.0-pre.14 发布点为 `3c09c0a4`（arm64-v8a 单 APK），`main` 已推送；`nb4a.properties`：`VERSION_NAME=4.18.0`、`VERSION_CODE=200`、`PACKAGE_NAME=com.throneflclash`。
- `releases/latest` = 稳定版 **v4.17.5**；最新预览 **v4.18.0-pre.14**（预览只保留最新一个）。v4.18.0 线已含 profile 合并、应用内更新安装、一键诊断导出、日志合并快路径、Android lint 基线、资源裁剪（APK −3.58 MB）、**仅 bett-rules 的规则源**（2,290 条目录 + 1 个 Flrone 自编模板）、出站模式切换关闭连接、**内置分流默认规则（6 条）+ 快捷操作预置面板 + FakeDNS/DNS object 启动默认**、预览默认 arm64-v8a 单 APK、**站点图标本地缓存 + 原生解码**（无 Google favicon 依赖），以及**内核 alpha.16/ext.12 升级**（Throne `8cf3333e`，保留 XHTTP/mKCP/VLESS Encryption/Juicity），并清除 B-box 时代标识（`flrone_ui` / `flrone_outbound_mode`，旧键读取时迁移）。
- Kotlin outbound 模型已整包删除；节点编辑/导入/校验/导出全部走 Go profile actions。配置构建走 Go `configBuild`（golden 56/56 字节一致，profile corpus 50/50），选择器运行时经 Go `autoSelector*`。
- Prism vendored 截至 `ace24eed`（2026-11-28），来源与本地补丁见 `docs/prism-upstream.md`。
- 门禁现状：`flutter analyze --fatal-infos`、全量 `flutter test`、JVM `:app:testOssDebugUnitTest`、三 ABI assemble、Go mobile 测试与 audit 脚本全绿；Kotlin 覆盖率地板 18%（实测约 22%），lint 基线只许缩小。真机冒烟由用户确认（2026-11-28）；持续遵守「不做虚拟机验证」的用户约束。
- 路线与剩余项见 `docs/roadmap.md`；逐轮变更见 `CHANGELOG.md`，不再在本文件维护历史叙事。

## 协作约定

- 子代理并发不设上限（用户 2026-11-30 明确要求）；每个子代理分支仍须先详细代码审计，通过后再合并。
- 未经用户明确要求**不发 stable**，只发 prerelease；预览只保留最新一个。
- 不跑 F-Droid 相关测试（flavor 与 `buildScript/fdroid/prebuild.sh` 保留，供以后上架）。
- 不做虚拟机验证；改动以 analyze / 单测 / CI 为准。

## 构建与测试

- CI 钉版：Flutter **3.50.0**（`E:\hu\toolchain\flutter-3.50.0`；共享 `flutter` 目录是 3.47.8，勿混用）、Go **1.27.4**、JDK 21、compileSdk 37 / targetSdk 36 / minSdk 24、NDK 28.2.13676358、Gradle 8.14.7（AGP 8.13.2 不兼容 Gradle 9）。
- 本地入口：`source tools/local-build/local-env.sh`；`bash tools/local-build/local-inputs.sh`（`--check` 只校验，`--only=flutter,core,schema,...` 跑子集，`--force*` 强制重建；kernel/AAR 是内容 stamp，未变秒级复用）。`CORE_JOBS=3` 可并行 3 ABI。
- 构建加速：仓库级 Gradle build cache + `kotlin.incremental`（覆盖机器全局关闭）；签名构建也启用 configuration cache，keystore 由 `WriteReleaseKeystore` task 物化。内核 `.so` 落在 `core/build/generated/throneJniLibs`，源码树 jniLibs 已删。CI 有 Flutter AAR / Go / 构建输入 artifact 复用（`build-inputs-<key>`）。
- schema 双写：`local-inputs --only=schema` 同时写 `app/src/main/assets/schema/sing-box.json` 与 `flutter/assets/schema/sing-box.json`，`--check` 比对两份；CI 先建 ThroneCore 再建 AAR，避免 AAR 打旧 schema。
- Dart 改动后必须重建 AAR（`local-inputs --only=flutter`），否则 APK 里仍是旧 UI。
- 门禁命令（裸跑取退出码，禁止 `cmd | tail` 等管道吞失败码）：

```bash
flutter analyze --fatal-infos
flutter test
./gradlew app:testOssDebugUnitTest
./gradlew --no-build-cache :app:testOssDebugUnitTest :app:jacocoTestReport :app:jacocoTestCoverageVerification
# patched core/ 下，Windows 需 CGO
CGO_ENABLED=1 CC=gcc go vet ./mobile/
CGO_ENABLED=1 CC=gcc go test ./mobile/ -count=1
python tools/diagnostics/action_contract.py
python tools/diagnostics/channel_audit.py
python tools/diagnostics/platform_duty_audit.py
python tools/diagnostics/settings_contract.py
python tools/diagnostics/symbol_audit.py
python tools/diagnostics/ffi_regression_test.py
python tools/diagnostics/github_governance.py
python tools/diagnostics/profile_corpus.py --check
python tools/diagnostics/config_golden.py --check
python tools/diagnostics/import_cycle_audit.py
python tools/diagnostics/import_cycle_audit.py --self-test
```

- 其余审计（`settings_audit`、`i18n_coverage`、`core_patch_audit`、`coverage_gate`、`aar_channel_audit`、`workflow_path_audit`、`legacy_reader_audit` 等）由 `ci.yml` 运行；`prism_diff.py` / `core_pin_report.py` 是手工工具，CI 不跑。
- `flutter/lib`（vendored `lib/ui/**` 除外）不得出现 import 环：`import_cycle_audit.py` 按库（`part` 归并）算 SCC，任何环都会让 CI 失败。
- 迭代时按改动面跑测试（`flutter test test/<相关>_test.dart`），提交/发版前跑全量；不要为提速删测试。按家族名看起来重复的测试文件各自守不同失效面，不要按家族删。
- dart format 门禁排除 `lib/ui/**`（vendored Prism）与 `lib/core/throne_ffi.dart`（bindgen 输出，另有 idempotence 校验）；其余 `lib`/`test` 必须格式干净。
- Android lint：`app/lint-baseline.xml` 冻结历史 findings，基线**只许缩小**（`updateLintBaselineOssDebug` 重新生成后必须 review diff）；新增 error 会使 `:app:lintOssDebug` 失败。PR 不跑 lint，nightly/full 才跑。
- 覆盖率：Flutter 插桩只在 nightly/full 跑（`coverage_gate.py` 地板）；PR 跑纯 `flutter test`。Kotlin JaCoCo 18% 地板同样只在 full 跑。
- F-Droid：CI 不再有 `fdroid-build`，不跑相关测试。

## 发布 SOP

- **预览（默认，本地构建上传）**：`source tools/local-build/local-env.sh` →（输入缺失时）`bash tools/local-build/local-inputs.sh` → `bash tools/local-build/local-release.sh`（`--build-only` 只打包到 `dist/` 不上传）。脚本按内容 stamp 自动刷新 kernel/AAR/schema，自动取该版本线最大 `vX.Y.Z-pre.N` + 1（读取失败即中止，不猜号）；签名用 `throne-release` keystore（路径/口令见 `docs/local-build.md`，换钥会使老设备无法覆盖安装）；**预览默认只出 arm64-v8a 单 APK**（`THRONE_ABIS` / `-Pthrone.abis` 可覆盖）+ `SHA256SUMS`，不带 `throne-update.json`，`prerelease=true`，不占 `releases/latest`。发布后删除更旧的预览 release。
- **正式（必须用户明确要求）**：在 `main` 上 dispatch `Stable release`（输入 `version=VERSION_NAME`），先 `workflow_call` `ci.yml` 跑全量门禁，再以 `channel=stable` / `build-number=999` 重建签名，发布 `vX.Y.Z` + `--latest`，资产含 3 APK + `SHA256SUMS` + `throne-update.json`。**不要**把 `-pre.N` release 改旗标转正（`github_governance.py` 会判 `release:preview-flag` / `release:preview-manifest` 违规，且 pre 的 versionCode 更低）。CI 失败按 `docs/release-runbook.md` 本地补发。
- 版本号：新版本线才 bump `nb4a.properties` 的 `VERSION_NAME`/`VERSION_CODE`（正则/字节级修改，保持 LF）；同一版本线连续预览由脚本自增 `N`。
- `CHANGELOG.md` 顶部必须有对应 `#### <version>` 段（`buildScript/release_notes.sh` 强校验），`CHANGELOG.zh-CN.md` 同版本同分组；无功能性变化不发预览。
- tag 规则 `^v\d+\.\d+\.\d+(-pre\.\d+)?$`；一 tag 一 release，不复用/改名/删除重建；发布前查重，dispatch 超时先看 run 列表。`gh` 不读 git proxy，前置 `HTTPS_PROXY=http://127.0.0.1:7890`（代理断连时 `gh api` 仍可用）。

## 命名与边界

- 显示名、`rootProject.name`、README 用 **Flrone**；`PACKAGE_NAME` / `applicationId` 保持 **`com.throneflclash`**（历史包名，改动会破坏升级与数据目录）。
- `UpdateChecker.REPOSITORY` 与 `flutter/lib/pages/about.dart` 的 `repositoryUrl` 必须指向 `yuedaochangmendian/flrone`；旧仓库 URL 会重定向。文档写新名，但 `throne-release.keystore`、`throne-update.json`、`throne_*` 符号、`FlClash` 引用属历史契约，不要顺手改名。
- 不引入 Rust/mihomo；内核只做 Throne 上游 patch 覆盖。

## 环境

- 工具链统一在 `E:\hu\toolchain`（`android-sdk`、`jdk21`、`flutter` / `flutter-3.50.0`、`go-1.27.4`、`gradle-home`、`pub-cache`、`sqlite3`）；C 盘旧路径为 junction，用户级环境变量已指向 `E:\hu\toolchain`。
- Git Bash：`source /e/hu/toolchain/env.sh`；PowerShell：`. E:\hu\toolchain\env.ps1`（必须保留 UTF-8 BOM，`ExecutionPolicy` 用 `-ExecutionPolicy Bypass`）。`local-env.sh` 会转 MSYS 路径，新增变量沿用 `_msys_path` / `_win_slash_path`。
- Windows `flutter test` 需要 `BACKUP_TEST_SQLITE=E:\hu\toolchain\sqlite3\sqlite3.dll`，缺了备份用例会静默裸崩。
- `setx` 会把引号写进值；用户变量用 `[Environment]::SetEnvironmentVariable(名称, 值, "User")` 设置。

## 已知坑（浓缩）

- **Android ICU regex ≠ 桌面 JVM**：禁止占有量词/嵌套量词；`safeRegex` 逐条编译 + `runCatching`，上报路径 `catch Throwable` 并对重启限流；正则改动需设备实跑（`d8` → `app_process`）才算验证。
- **跨语言契约必须双端 grep**：`flutter analyze` 不校验 MethodChannel 方法名；改通道/op/payload 后全文核对 Dart/Kotlin/Go，并跑 `action_contract` / `channel_audit` / `platform_duty_audit` / `settings_contract`。审计脚本自身的放行型假阴性比没有更糟——字符串匹配要兼容双引号，不可定界时响亮失败。
- **数据单写者**：迁移成「hand-over」的表要立刻切断旧读者；「只写不读的持久化 = 没有持久化」；Action「入队即返」的 API 不要包 retry/timeout。
- **profiles/catalog 空列表诊断**：先看 `data.profilesView`（目录/exists/行数/解析错误）与备份页「宿主读取」「目录」两行；`DartProfileStore.directory` 必须在 `BboxBridge.install()` 时设置，否则首次 catalog 刷新缓存空列表并跨重启复现。
- **二引擎/UI 线程**：`merged_platform_ui_thread` 默认开启，main 线程构造的任何 `FlutterEngine`（含 headless）其 Dart 同步工作直接吃 UI 帧预算；`FlutterEngineGroup` 还共享 isolate group 堆/GC。真要隔离用 spawned isolate 或非 main 线程创建引擎。broadcast 流没有监听者就是静默黑洞——`connect()` 与 `listen()` 要原子绑定。
- **Windows 本地**：`flutter pub get` 会把 `pubspec.lock` 写成 `pub.flutter-io.cn`，提交前恢复 `pub.dev`；`Process.myPid()` 在 JVM 单测是 Stub 抛异常，用可注入 provider；`Isolate.run` 闭包必须写在顶层函数。
- **git**：仓库有大量 linked worktree；fetch 未成功前严禁 `git reset --hard origin/main`；squash 后用 `git checkout -B <branch> origin/main` + cherry-pick，不用 rebase；解冲突用 `git checkout --merge` 不用 `--ours`；`gh pr merge` 后用 `pr view --json state` 验证 MERGED。
- **CI 边界**：`ci.yml` 只在 PR、nightly（03:17 UTC）与 stable `workflow_call` 运行，合 `main` 不跑 CI、不发预览；`Stable release` 必须在 `main` dispatch；治理脚本每周跑；`main` 分支保护当前未启用（`docs/github-workflow.md` §8.1）。
- **部分设置需重启应用**：`app.restart`（`triggerFullRestart`：停服务 + ProcessPhoenix）用于「restart required」类设置；UI 未生效先确认是否需重启，而不是直接判定功能失效。
- **发布连续性**：工作树干净、提交已在 `main` 才发预览；`N` 读取失败绝不猜号；`throne-release` keystore 不能更换。
- **测试/资源**：lint 基线只许缩小；不要按测试家族名删测试；资源裁剪只删可证明无引用的项。

## 文档索引

`docs/architecture.md`（模块/依赖方向）、`docs/roadmap.md`（路线）、`docs/release-runbook.md`（发版与补发）、`docs/github-workflow.md`（分支/PR/tag/release/更新器契约）、`docs/local-build.md`（本地全量构建与签名）、`docs/device-checklist.md`（设备回归）、`docs/transport-invariants.md`（传输层约束）、`docs/prism-upstream.md`（vendored UI 来源/同步）、`docs/core-upgrade.md`（内核升级）、`docs/perf-baseline.md`（性能基线）、`docs/naming.md`（命名）、`docs/adr/`（0001–0008，0003 为空号保留）、`README.md` / `readme/README_zh.md`、`CHANGELOG.md` / `CHANGELOG.zh-CN.md`。
