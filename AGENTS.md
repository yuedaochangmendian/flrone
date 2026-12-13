# Flrone（原 throne-flclash-ui）

> **本分支 `coui` 的约定（覆盖下文冲突项）**：Flutter UI 将整体重写为 Kotlin/Compose + COUI（ColorOS 17）。
> 详见 `docs/compose-rewrite/spec.md`。本分支额外允许：**模拟器验证**（观感与交互自验，主线仍不要求）；
> 新应用为独立工程 **`E:\MyApplication`**（AGP 9.4.0，COUI 要求 ≥9.1；`:coui` 模块方案已废弃），
> 包名 `com.throneflclash.coui`、minSdk 33、release 仅 arm64-v8a。版本线为 5.0.0，永不合并 main。
> 发布：本仓库 `v5.0.0-pre.N` prerelease，tag 指向 coui 分支 HEAD，发布说明注明源码工程与提交号。
> 进度：M1–M7 已完成（2026-12-13，v5.0.0-pre.1），详见 `E:\MyApplication\docs\PROGRESS.md`。

Flrone 是 sing-box 内核的 Android GUI：Throne 引擎 + Flutter/Prism UI，Kotlin 宿主负责桥接与平台能力。仓库 `https://github.com/yuedaochangmendian/flrone`，本地工作目录 `E:\hu\work\flrone`，包名 `com.throneflclash`。全仓库 UTF-8 / LF（`.gitattributes` 强制 `eol=lf`）。

## 架构与数据所有权

- 模块：`:app`（Kotlin 宿主/桥接）、`:core`（JNI/`libcore.so`）、`:model`（纯 Kotlin 模型）、`flutter/`（预编译 AAR `io.flrone.ui:flutter_release:1.0`，被 gitignore；Dart 改动后必须重建）。
- 内核：`THRONE_CORE_REF`（`nb4a.properties`）钉上游 throneproj/Throne；patch 在 `buildScript/core-patch/`；内核日志噪音不在本仓库修；热路径 Go，不引入 Rust（ADR 0007）。
- 数据单写者（ADR 0005/0006）：无 Room，每份数据一个文件、一个写者。Dart 独占 `documents/profiles.json` 与 `profile_selection.json`；Kotlin `SettingsJsonStore` 独占 `settings.json` / `markers.json`；Go 独占 `documents/route_*.json`。`.thrbackup` 恢复仍是支持路径。
- 跨语言数据面：Go action bus（`profile*`、`configBuild`、`autoSelector*` 等）+ `profiles.platform` ops。新增/改名 op 必须同步 Dart/Kotlin/Go，并跑 `action_contract` / `platform_duty_audit`。
- 规则集：`srslist.h` 由 `gen_srslist.py` 从固定 bett-rules 提交生成（仅 bett-rules，2,290 条）；`check_routeprofiles.py` 校验条数；运行时 `seedIfChanged` 覆盖旧目录。
- 首次启动默认：缺 `global_route_rules.json` 时 Go 返回 7 条默认规则（DNS/屏蔽 QUIC/私有 IP/私有域名/resolve/AI/China）；FakeDNS、DNS object 与 TUN/端口默认对齐模板；已有 settings/规则文档优先。
- 目录：`app/src/main/java/io/flrone/`（桥接/宿主）、`flutter/lib/`（UI/服务/数据；`lib/ui/` 为 vendored Prism）、`buildScript/core-patch/`、`tools/diagnostics/`、`tools/local-build/`、`docs/adr/`。

## 当前状态（2026-12-02）

- `main`：Throne `8cf3333e` + `yuedaochangmendian/sbextend v1.15.0-alpha.16-xiaobaf14g.2-flrone.1`（throneproj alpha.16 基底 + MiChongs REALITY/XHTTP/VLESS Encryption/mKCP；sing/sing-tun/tailscale 以源码放在 `buildScript/core-patch/localmods`），`VERSION_NAME=4.18.0` / `VERSION_CODE=200`。
- 发布：stable `v4.17.5`（`releases/latest`）；最新已发布预览 `v4.18.0-pre.16`（`0bf1d9ed`）。预览只保留最新一个。
- 门禁：1522 个 Flutter 测试 / 671 个 JVM 测试；Kotlin JaCoCo 约 24.7%（地板 18%）；三 ABI、Go mobile 与 audit 全绿。
- 内核归属：运行时**不创建 service engine**（不 install、不 prewarm）。UI 引擎始终通过进程级 `NativeCoreOwner` 启动/接管内核并用 `KernelWorker.adopt`；磁贴/开机/always-on 在 accepted config 仍匹配时直接原生启动，否则 Kotlin `NativeConfigBuild`（`ConfigPrepare` + `Core.runAction("configBuild")`）首次构建。UI 不在时，通知/磁贴的 reload 与切节点走 `BaseService.reloadNative()` 原生重建（`close` → `NativeConfigBuild` → `start`）。**订阅自动更新与 Bettbox 同款**：UI 前台时由 24 h profiles 定时器把到期订阅交给 UI 的 Dart 队列（多订阅间隔 2 s）；UI 关闭/不在前台时没有后台轮询，下次前台 resume 由 missed-update 检查（5 s 延迟、60 s 节流，`subscription.due`，只按成功更新时间 + 1 分钟宽限判定）补齐到期订阅。仍不新建 document-only service engine（其 KernelService 会抢进程级 Go message port）。旧 service engine 类、`ServiceBridge`、`service_entry.dart` 与 `KernelProxy` 已物理删除（2026-12-02）；`KernelProxyException` 保留在 `kernel_control.dart`。磁贴/开机原生启动若带 `deferRuleSets=true`，由 `NativeRuleSetUpdate` 按 15/60/300 s 重试 `instance_update_rule_sets`，不再留下空规则集。
- Prism vendored 截至 `ace24eed`，来源/补丁见 `docs/prism-upstream.md`。
- 路线见 `docs/roadmap.md`，逐轮变更见 `CHANGELOG.md`；本文件只保留操作约定。

## 协作约定

- 子代理并发不设上限；每个子代理分支必须先详细审计，通过后再合并。
- 未经用户明确要求**不发 stable**；预览只保留最新一个。
- 不跑 F-Droid 相关测试（flavor 与 `buildScript/fdroid/prebuild.sh` 保留）。
- 不做虚拟机验证；以 analyze / 单测 / CI / 用户真机冒烟为准。

## 构建与测试

- 钉版：Flutter **3.50.0**（`E:\hu\toolchain\flutter-3.50.0`；共享 `flutter` 为 3.47.8，勿混用）、Go **1.27.4**、JDK 21、compileSdk 37 / targetSdk 36 / minSdk 24、NDK 28.2.13676358、Gradle 8.14.7（不支持 Gradle 9）。
- 本地入口：`source tools/local-build/local-env.sh`；`bash tools/local-build/local-inputs.sh`（`--check` 校验，`--only=flutter,core,schema,...` 跑子集，`--force*` 重建；kernel/AAR 按内容 stamp 复用）。`CORE_JOBS=3` 可并行 3 ABI。
- schema 双写：`local-inputs --only=schema` 同时写 app 与 flutter 两份；CI 先建 ThroneCore 再建 AAR。
- Dart 改动后必须重建 AAR（`local-inputs --only=flutter`）。
- 门禁命令（裸跑取退出码，禁止管道吞失败码）：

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
python tools/diagnostics/settings_key_lists_contract.py
python tools/diagnostics/symbol_audit.py
python tools/diagnostics/ffi_regression_test.py
python tools/diagnostics/github_governance.py
python tools/diagnostics/profile_corpus.py --check
python tools/diagnostics/config_golden.py --check
python tools/diagnostics/import_cycle_audit.py
python tools/diagnostics/import_cycle_audit.py --self-test
```

- 其余审计（`settings_audit`、`i18n_coverage`、`core_patch_audit`、`coverage_gate`、`aar_channel_audit`、`workflow_path_audit`、`legacy_reader_audit` 等）由 `ci.yml` 跑；`prism_diff.py` / `core_pin_report.py` 为手工工具。
- `flutter/lib`（vendored `lib/ui/**` 除外）不得有 import 环；迭代按改动面跑测试，提交/发版前跑全量；不要删测试。
- dart format 排除 `lib/ui/**` 与 `lib/core/throne_ffi.dart`；其余 `lib`/`test` 必须干净。
- lint：`app/lint-baseline.xml` 只许缩小；新增 error 会使 `:app:lintOssDebug` 失败。
- 覆盖率：Flutter 插桩仅 nightly/full（`coverage_gate.py`）；Kotlin JaCoCo 18% 地板仅在 full 跑。

## 发布 SOP

- **预览（默认）**：`source tools/local-build/local-env.sh` → 缺输入时 `bash tools/local-build/local-inputs.sh` → `bash tools/local-build/local-release.sh`（`--build-only` 只到 `dist/`）。脚本按 stamp 刷新 kernel/AAR/schema，自动取该线最大 `vX.Y.Z-pre.N` + 1；读取失败即中止。签名用 `throne-release` keystore（见 `docs/local-build.md`，换钥会破坏覆盖安装）；预览默认 arm64-v8a 单 APK + `SHA256SUMS`，不带 `throne-update.json`，`prerelease=true`；发布后删除更旧预览。
- **正式（必须用户明确要求）**：在 `main` dispatch `Stable release`（`version=VERSION_NAME`），先跑 `ci.yml`，再以 `channel=stable` / `build-number=999` 构建，发布 `vX.Y.Z` + `--latest`，资产含 3 APK + `SHA256SUMS` + `throne-update.json`。不要把 `-pre.N` 改旗标转正；失败按 `docs/release-runbook.md` 补发。
- 版本号：新版本线才 bump `nb4a.properties`（正则/字节级，保持 LF）；同线预览由脚本自增。
- `CHANGELOG.md` 顶部必须有对应 `#### <version>` 段，`CHANGELOG.zh-CN.md` 同版本同分组；无功能变化不发预览。
- tag 规则 `^v\d+\.\d+\.\d+(-pre\.\d+)?$`；一 tag 一 release，不复用/改名/删除重建；发布前查重，dispatch 超时先看 run 列表。`gh` 不读 git proxy，前置 `HTTPS_PROXY=http://127.0.0.1:7890`。

## 命名与边界

- 显示名、`rootProject.name`、README 用 **Flrone**；`PACKAGE_NAME` / `applicationId` 保持 **`com.throneflclash`**（改动会破坏升级与数据目录）。
- `UpdateChecker.REPOSITORY` 与 about 页 `repositoryUrl` 必须指向 `yuedaochangmendian/flrone`；`throne-release.keystore`、`throne-update.json`、`throne_*` 符号、`FlClash` 引用属历史契约，不要顺手改名。
- 不引入 Rust/mihomo；内核只做 Throne 上游 patch 覆盖。

## 环境

- 工具链统一在 `E:\hu\toolchain`（SDK、JDK 21、Flutter 3.50.0、Go 1.27.4、Gradle home、pub cache、sqlite3）；C 盘旧路径为 junction。
- Git Bash：`source /e/hu/toolchain/env.sh`；PowerShell：`. E:\hu\toolchain\env.ps1`（必须 UTF-8 BOM；ExecutionPolicy 用 `Bypass`）。`local-env.sh` 负责 MSYS 路径转换。
- Windows `flutter test` 需要 `BACKUP_TEST_SQLITE=E:\hu\toolchain\sqlite3\sqlite3.dll`，否则备份用例会裸崩。
- 用户环境变量用 `[Environment]::SetEnvironmentVariable(名称, 值, "User")`；`setx` 会把引号写进值。

## 已知坑

- **Android ICU regex ≠ JVM**：禁止占有量词/嵌套量词；`safeRegex` 逐条编译 + `runCatching`；正则改动需设备实跑才算验证。
- **跨语言契约双端 grep**：`flutter analyze` 不校验 MethodChannel 方法名；改通道/op/payload 后核对 Dart/Kotlin/Go，并跑 `action_contract` / `channel_audit` / `platform_duty_audit` / `settings_contract`。
- **数据单写者**：迁移成 hand-over 后立刻切断旧读者；只写不读的持久化等于没有持久化；入队即返的 action 不要包 retry/timeout。
- **profiles/catalog 空列表**：先看 `data.profilesView`（目录/exists/行数/解析错误）与备份页「宿主读取」「目录」；`DartProfileStore.directory` 必须在 `FlroneBridge.install()` 时设置，否则首刷缓存空列表并跨重启复现。
- **二引擎/UI 线程**：`merged_platform_ui_thread` 默认开启，main 线程构造的 FlutterEngine 会吃 UI 帧预算；需要隔离时用 spawned isolate 或非 main 线程；broadcast 流无监听者即静默丢事件，`connect()` 与 `listen()` 要原子绑定。
- **Windows 本地**：`flutter pub get` 会把 `pubspec.lock` 写成 `pub.flutter-io.cn`，提交前恢复 `pub.dev`；JVM 单测里 `Process.myPid()` 是 Stub，用可注入 provider；`Isolate.run` 闭包必须写在顶层函数。
- **git**：大量 linked worktree；fetch 未成功前严禁 `git reset --hard origin/main`；squash 后用 `git checkout -B <branch> origin/main` + cherry-pick；解冲突用 `git checkout --merge`。
- **CI 边界**：`ci.yml` 只在 PR、nightly（03:17 UTC）与 stable `workflow_call` 运行；合 `main` 不跑 CI、不发预览；`Stable release` 必须在 `main` dispatch；治理脚本每周跑。
- **部分设置需重启**：`app.restart`（停服务 + ProcessPhoenix）用于 restart-required 设置；UI 未生效先确认是否需重启。
- **发布连续性**：工作树干净、提交已在 `main` 才发预览；`N` 读取失败绝不猜号；`throne-release` keystore 不能更换。
- **测试/资源**：lint 基线只许缩小；不要按测试家族名删测试；资源裁剪只删可证明无引用的项。

## 文档索引

`docs/architecture.md`、`docs/atomic-write-protocol.md`、`docs/backup-restore.md`、`docs/roadmap.md`、`docs/release-runbook.md`、`docs/github-workflow.md`、`docs/local-build.md`、`docs/device-checklist.md`、`docs/transport-invariants.md`、`docs/prism-upstream.md`、`docs/core-upgrade.md`、`docs/perf/perf-baseline.md`、`docs/naming.md`、`docs/adr/`（0001–0008，0003 空号）、`README.md` / `README.zh-CN.md`、`CHANGELOG.md` / `CHANGELOG.zh-CN.md`。
