# 应用结构

Flrone 是一个多模块工程：Android 宿主/桥接（Kotlin）、JNI 内核 shim、仅承载显示类型的 Kotlin `model`、Flutter/Dart 界面与文档引擎、以及负责 profile 编解码与配置构建的 Go 内核覆盖层。本文记录模块边界和依赖方向；命名词汇见 `docs/naming.md`，数据权威见 ADR 0005/0006。

## 命名分层

前缀标识层，领域词标识职责：`Flrone*` 是 Kotlin 宿主/桥接，`Dart*` 是 Kotlin 侧对 Dart 文档的只读适配，`Box*` 是 Flutter 控制面（B-box 血统，不是品牌），`Prism*` 是 vendored UI kit（`flutter/lib/ui` 是唯一 UI 权威），`Throne*` / `throne_*` 属于 FFI 与 Go 内核 legacy。`Configuration*` / `Node*` / `Subscription*` 才是 app 词汇；`RouteProfile*` 是另一类文档概念，`TurnProfiler` 是性能剖析器，均不含配置语义。

UI 词汇迁移已完成 Dart 侧：核心类/文件改为 `Configuration*`，页面 widget 文件统一为 `*_page.dart`，每个页面独立成文件（多 page 聚合库已拆分，非页面表单/菜单放在同目录的非 `_page` 文件）；`profiles.json`、`profile_selection.json`、wire/settings key、`selectedProfileId`、`ProfilesDocument` 等格式与桥接名保持原样，Kotlin 域与历史包名也暂不迁移——`selectedProfileId` 在 dashboard wire 上指配置 id、在 selection 文档里指成员 id，不能机械替换。`python3 tools/diagnostics/naming_audit.py --strict` 只读统计 `Profile*`/`Configuration*`、legacy Kotlin 包、`selectedProfileId` 出现点与页面后缀异常；已知边界作为说明输出，不据此改名。

## 顶层模块

| 路径 | Gradle 模块 | 命名空间 | 职责 |
| --- | --- | --- | --- |
| `app/` | `:app` | 混合 `io.flrone.bridge` / `io.flrone.flutter` / 历史 `io.nekohasekai.sagernet` | Android 宿主/桥接：Activity/service、平台能力、Dart↔Go 桥接与文档读写；不再承载 profile 编解码（导入/导出/校验/规范化已移交 Go） |
| `core/` | `:core` | `io.flrone.core` | JNI shim（`libcore.so`）、`TunInterface`、`CorePlatform`、`throne_*` C ABI 的 Kotlin 侧 |
| `model/` | `:model` | `io.flrone.model` | 仅 UI 显示类型（`FlroneStatus`/`Traffic`/`ProfileInfo`/`ProxyGroup` 等），无 Android 依赖，不含出站协议模型 |
| `flutter/` | —（预编译 AAR） | `io.flrone.ui` | Flutter UI、Dart profiles 文档服务（`profiles.json` 唯一写者）、UI 内核驱动；UI 引擎通过进程级 `NativeCoreOwner` 原生启动并 adopt 内核；service engine 生产路径与旧类均已删除；通过 `flutter_release-1.0.aar` 链接进 app |
| `buildScript/core-patch/` | — | Go `mobile` 包 | Go 内核覆盖层：action bus、C ABI、profile 编解码（导入/导出/校验/规范化/模板）、配置构建、测试配置 |
| `tools/` | — | Python/Dart | 构建、诊断、审计、生成器 |

Gradle 只包含 `:app`、`:core`、`:model`；Flutter 模块由 `flutter build aar` 产出，不进入 `settings.gradle.kts`。

## 依赖方向

```
app ──► model
 │
 ├──► core（JNI）
 └──► io.flrone.ui:flutter_release（AAR）
             │
             └── dart:ffi ──► libthrone.so（Go mobile 包）
```

- `model` 只是 UI 渲染用的显示类型，不依赖 `app`/`core`/Flutter；
- `core` 只依赖 Android/NDK 与自身 JNI，不反向依赖 `app`；
- `app` 可以依赖 `model`、`core` 和 Flutter AAR；
- Flutter 只通过 method channel 与预编译 AAR 和 app 通信，通过 `dart:ffi` 找 `libthrone.so`；
- profile 编解码归 Go 覆盖层（`profileImport`/`profileExport`/`profileValidate`/`profileNormalize`/`profileNewOutbound`/`profileMigrate` 等 action）；Kotlin 只调用 action 并处理平台副作用，不再持有出站协议模型；
- Go 覆盖层不依赖 Kotlin/Dart 源码，只共享 C ABI/JSON 契约。

## 包边界

- `io.flrone.bridge`：平台/桥接职责（设置、备份、通知、Wi-Fi、日志、配置准备 `ConfigPrepare`）。
- `io.flrone.flutter`：Flutter engine、调度类（service engine 与旧类均已删除）、MethodChannel 宿主与 `KernelServiceActions`。
- `io.flrone.core`：JNI/C ABI、TUN、平台回调。
- `io.flrone.model`：仅显示/`ProfileInfo` 类型（无出站协议模型）。
- `io.nekohasekai.sagernet` / `moe.matsuri.nb4a`：Throne 血统的历史实现。仍承担 Android 入口、服务/推送/更新/路由与数据文档（settings/markers 写入、profile 行读取）；profile 的编辑/导入/校验已移交 Go，旧 `outbound` 模型包已删除；**不是新代码的落点**，新平台/桥接代码写进 `io.flrone.*`。包名保持是为了 Manifest/服务/原生回调与升级兼容，不做全量重命名。

## 数据与配置路径

- `documents/profiles.json`：Dart 唯一写者，Kotlin/Go 只读；
- `documents/profile_selection.json`：选择状态（ADR 0008 S4）——**唯一权威**。所有选择决策都以该文件为准：`config.prepare` 只从它解析要构建的成员（`ProfileSelectionStore`，实现于 `app/src/main/java/io/flrone/bridge/ProfileSelectionStore.kt`），文档缺失时回退首条配置，完全无配置则拒绝启动；它不再读 `settings.selectedProxy`。`config.build` 只读同一文档；fixture 与 buildTest 仍走 settings，仅供测试。settings 里的 `profileId`/`profileCurrent` 是**派生镜像**（唯一写者 `SelectionMirror`，`app/src/main/java/io/flrone/bridge/SelectionMirror.kt`），由 `config.prepare` / `selection.mirror` 写入，供 widget、快捷开关、通知和前台服务等平台面使用，**永不回读为权威**；最后一次 `lastProfileId` 偏好副本已删除，Dart 侧的 `SelectionRestore`（`flutter/lib/data/selection_restore.dart`）通过 `readSelection` 直接读该文档。开机接收器（`BootReceiver.kt`）与磁贴动作接收器（`appwidget/WidgetActionReceiver.kt`）同样通过文档/SelectionMirror 读写，不另立选择副本。`currentGroupId` 是成员所属分组（可与 `current_group` 不同），当前构建无消费方；
- `documents/settings.json`：唯一设置权威（`ThroneSettings` / `SettingsJsonStore`，由 `app/src/main/java/io/nekohasekai/sagernet/database/SettingsJsonStore.kt` 与 `app/src/main/java/io/flrone/flutter/FlroneBridgeSettingsHandlers.kt` 的通道 handler 维护）。SharedPreferences overlay 已从 wire（`settingsWire()`）和写路径移除：`settings.set` / `settings.patch` 遇到未知 key 直接报错（`FlroneBridgeSettingsHandlers.kt` 的 handler），启动时 `migrateSettingsOverlay()` 一次性把旧 overlay 折叠进文档并清空，不再作为第二个读源。`settings.patch` / `settings.reset` 一次提交（`SettingsJsonStore.apply` / `SettingsStore.withBatch`：一次读-改-写 + 一次 fsync），不再逐 key 落盘；Go 侧 `configBuild` 读取的 SettingsRegistry 共享行默认值/校验器由 `tools/gen_settings_defaults.py` 从 `SettingsRegistry.kt` 生成到 `settings_defaults_table.go`（Android-only 行仍在 `settings_defaults.go`）。`documents/markers.json` 同样由 Kotlin 写、Go 只读；
- `documents/route_object.json`：version-2 路由 profile 库（`{version, name, profiles[], revision}`），按 settings 的 `current_route_id` 选表；Go 是日常唯一写者（`writeRouteObject` / `restoreRouteObject`），Dart `flutter/lib/services/route_documents.dart` 是 bus 断开时备份恢复的已登记直写回退；Kotlin/Dart 的只读视图走 action bus。旧的 `global_route_rules.json` 单表与 Kotlin `RouteJsonStore` 只读视图均已不存在。
- 配置构建：Dart `KernelService` → Kotlin `config.prepare` → Go `configBuild` → 原生 `NativeCoreOwner.start`；磁贴/开机首发由 Kotlin `NativeConfigBuild` 执行同样两步。Kotlin 不生成配置。
- 内核归属：`NativeCoreOwner` 是进程级唯一原生句柄持有者；UI 引擎只 adopt，不因 Activity 销毁而关闭。生产路径不创建 service engine；磁贴/开机/always-on 在 accepted config 匹配时直接原生启动，否则 Kotlin 首次构建；UI 不在时 reload/切节点由 `BaseService.reloadNative()` 关闭并原生重建。**订阅自动更新与 Bettbox 同款**：UI 前台时由 24 h profiles 定时器把到期订阅交给 UI 的 Dart 队列（多订阅间隔 2 s）；UI 关闭/不在前台时没有后台轮询，下次前台 resume 由 missed-update 检查（5 s 延迟、60 s 节流，`subscription.due`，只按成功更新时间 + 1 分钟宽限判定）补齐。仍不新建“纯文档” service engine，因为其 KernelService 会抢进程级 Go message port。磁贴/开机原生启动若 `deferRuleSets=true`，`NativeRuleSetUpdate` 会按 15/60/300 s 重试 `instance_update_rule_sets`，避免规则集一直为空。
- 测试配置：Kotlin 测速会话 → `build_test_config` host call → Go `buildTestCoreConfig`。

## 构建入口

```bash
source tools/local-build/local-env.sh
bash tools/local-build/local-inputs.sh          # Flutter AAR + Go 内核 + schema + 路线集 + dashboard（按内容戳复用）
bash tools/local-build/local-release.sh         # 预览构建/签名/上传（--build-only 只构建到 dist/）
```

`local-inputs.sh` 的 `core`/`flutter` 步骤按内容戳复用（overlay/ABI/PGO/NDK 或 Dart/assets/pubspec 不变则跳过重建），`--check` 校验存在且最新，`--only=…` 只跑子集，`--force-core`/`--force-flutter`/`--force-schema`/`--force-route`/`--force-dashboard`（或 `--force`）强制重建；`CORE_JOBS=N` 并行编译多个 ABI（默认 1，受限环境保持串行）。Gradle 对 debug/test/未签名构建启用配置缓存，签名的 release 走 `--no-configuration-cache`（签名在配置阶段写 keystore）；`local-release.sh` 以 `THRONE_CHANNEL=preview THRONE_BUILD=N` 调 `app:assembleOssRelease`。

CI 使用 `:app:testOssDebugUnitTest`、`:app:assembleOssDebug`、Flutter analyze/test 与 Go mobile/审计；模块路径过滤由 `tools/diagnostics/workflow_path_audit.py` 校验。CI 只在 PR 与正式版门禁（`workflow_call`）运行，合并 `main` 不触发（见 `docs/local-build.md`）。