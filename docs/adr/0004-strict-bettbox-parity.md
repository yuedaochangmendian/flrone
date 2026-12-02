# ADR 0004 — 严格 Bettbox 桥接架构（取代 ADR 0002 决策 3/8）

- 日期：2026-11-18
- 状态：已接受，分阶段执行
- 取代：`0002-bettbox-alignment.md` 的**决策 3**（保留 424 typed 导出、不动 bindgen）与**决策 8**（双 engine/状态管理留二期）；0002 的数据权威边界（Room 直写、profiles/groups 剩余不迁）继续有效
- 影响范围：内核构建、JNI shim、Kotlin 桥接、Dart FFI、CI、F-Droid、发布链

## 背景

ADR 0002 已经把**协议层**对齐到 Bettbox（`throne_invoke_action`、`Action/ActionResult`、id→Completer、长驻 isolate、message port），并在当时选择保留 gomobile Java 桥与全部 typed 导出作为 handler 实现，双 engine/状态管理留到二期。

2026-11-18 的 P0 调研给出了新的硬事实：

1. **核心侧可以纯 c-shared 构建。** `go build -buildmode=c-shared` 加一个 4 行 `package main` 包装即可产出 425 个 `throne_*` 导出；stripped arm64 78.9 MiB，与 gomobile AAR 里的 `libthrone.so` 量级相同。去掉 `_ "github.com/sagernet/gomobile"` 空导入后产物不变（425 符号），gomobile 不是运行前提。
2. **Dart 生产路径只用约 26/425 个导出（≈6%）。** 其余约 399 个是生成的死面；保留它只增加 bindgen/契约维护成本。
3. **平台面可以 20 槽收敛到 4 槽。** `throne_callbacks_t` 现有 19 个平台回调 + 1 个 `release_object`；`FlroneCorePlatform` 的每个职责已经是 JSON 进出，可合并为一个 `platform_request(method, json) -> json`，只保留高频 tun 回调 `protect`、`resolver_process` 和内部 `release_object`。
4. **Kotlin 仍有 26 个文件 import `io.throneproj.mobile.*`（27 个类型）。** 这是去 gomobile 的真实成本；FFI 路径已具备 lifecycle/WARP/quic/action bus，主要缺口是平台回调与同步 `runAction` 孪生。
5. Bettbox 的 3 回调模型是 Mihomo 窄平台面决定的；Throne 的 `PlatformInterface` 更宽，因此本 ADR 采用 **4 槽（3 平台 + platform_request）**，不是逐字 3 回调。

## 决策

1. **保留 Throne 内核**（sing-box、协议/配置面不变），不引入 Mihomo。
2. **原生面统一为 c-shared `libthrone.so`**：标准 `go build -buildmode=c-shared` + `buildScript/cgoentry` 包装；不再由 gomobile 生成 Java 桥。C ABI（`throne_*`）是唯一原生契约。
3. **平台回调收敛到 4 槽**：
   - `protect`、`resolver_process`（tun-scoped，高频，不能走 JSON）；
   - `release_object`（JNI 引用回收，shim 内部）；
   - `platform_request(method: string, payload: json) -> json`（吞掉 DNS、通知、接口监控、WiFi、连接归属、包名等 15+ 职责）。
   Kotlin 侧把现有 `NativeInterface` 与 `FlroneCorePlatform` 合并为一个 JSON 平台门面，删除双写。
4. **单一控制面**：Dart FFI/action bus 拥有 lifecycle 与内核控制；Kotlin 只保留 Android 平台职责（VpnService/TUN fd、通知、`state.stats`、`wifi.watch`、`apps.*`、SAF、data path、FFI 交接）。在 P4 删除 channel fallback、AIDL/handover 双路径。
5. **typed 导出退役**：P3 之后不再生成 340 个 Java→Go 包装；`tools/bindgen` 只保留 c-shared 所需的最小头文件/绑定，`symbol_audit.py`/`channel_audit.py`/`action_contract.py` 按新契约调整，不以放宽门禁修红。
6. **数据权威边界不变**：Room 仍是 profiles/groups 权威，路由文档仍归 Go；`profile*` 剩余与 `groups.*` 的控制面/模型归属不迁。严格对齐的是**桥接层**，不是出站协议模型或存储层。
7. **分阶段、可回滚**：P3 之前 gomobile AAR 仍是发布路径；c-shared 先作为并行产物验证，切换时保留一个版本的 AAR 回退开关。

## 分期

| 期 | 内容 | 验收 | 估算 |
| --- | --- | --- | --- |
| P1（本 ADR） | `buildScript/cgoentry` + `build-cshared.sh` + ADR 0004；不动应用 | 本地 `build-cshared.sh` 产出 3 ABI，425 符号；现有 AAR/CI 不受影响 | 1–2 天 |
| P2 | 平台门面：`throne_callbacks_t` 20→4，`platform_request` JSON schema；Kotlin `FlroneCorePlatform` 吸收 `NativeInterface` | 连接/通知/DNS/分应用/接口监控/TV 回归；回调表 4 槽；无 gobind PlatformInterface 调用 | 5–8 天 |
| P3 | Kotlin 去 gobind：lifecycle/WARP/quic/runAction 切到 C ABI；`Func`→自有 CancelToken；删除 26 个 import / 27 类型；`ThroneCore.aar` 从构建链移除 | arm64 真机 + 模拟器连接/测速/订阅/备份全链路；CI 只产 `libthrone.so`；F-Droid prebuild 同步 | 3–4 天 |
| P4（已完成） | 单控制面清理：speedTest 与五个 `speedTestSession*` 会话控制收进 action bus；删除死 visible 方法与 `groups.nodes` channel fallback；handover/AIDL 双路径清除 | 冷启动/强杀/接管/通知/磁贴回归；`channel_audit` 新契约全绿 | 2–3 天 |
| P5 | 死面清理与门禁：0 调用 extern/方法、`suspend`/`updateNetworkPath`、文档/CI/F-Droid/发布链 | 三方契约门禁、设备清单、稳定 prerelease | 1–2 天 |

### 实施进展（2026-11-18）

- **P1 完成**（PR #128）：`buildScript/cgoentry` + `build-cshared.sh`，3 ABI 的 425 导出验证通过。
- **P2a 完成**（PR #129）：`platform_request` 门面，首批迁移 `use_proc_fs` / `package_names_by_uid` / `clear_dns_cache`。
- **P2b 完成**（PR #134）：其余平台职责全部迁移；回调表从 22 项收敛到 5 项——`protect`、`resolver_process`、`release_object`、`cancel_token_invoke`（DNS 取消令牌，最后一项非 JSON 回调）、`platform_request`。`CorePlatform` 接口只剩 `platformRequest`。
- **P2b 收口（4 槽）**：DNS 取消令牌也折进 `platform_request`——`Core.exchangeOnCancel(ctx)` 只传 ctx，`throne_ExchangeContext_onCancel(int64_t handle)` 去掉 `void *` 参数；Go 用 `platformCancelToken{ctx}` 调 `platform_request("dns_cancel", {"ctx": ...})`，Kotlin 用 ctx 键控的 `CancellationSignal` map 取消/移除。回调表最终 4 项：`protect`、`resolver_process`、`release_object`、`platform_request`；`CancelToken` 类从 Kotlin/C++/Go/Dart 全部移除。
- **P3 完成**（PR #130–#133）：`throne_run_action` / `throne_host_call` JSON 宿主桥、`CoreInstance` 生命周期、`NativeInterface` 与 `LocalResolverImpl` 删除、测试轮询 hub、日志 sink；Kotlin 主源码**零** `io.throneproj.mobile` / `go.Seq` import，`ThroneCore.aar` 从 app classpath 与 CI/F-Droid 构建链移除，只产 `deployment/android-cshared/<abi>/libthrone.so`。
- **P4 完成**：speedTest 与五个 `speedTestSession*` 控制已全部走 action bus（`platform_request` → `FlroneTestSessions`）；`speedTestSessionVisible` 这个死 visible 方法已删（可见性需求信号保留在 `groups.testSession.visible` channel，无 core 也能工作）；`groups.nodes` 的 channel fallback 已移除（`groupNodes` action 读 Dart 文档且带 revision 缓存）；channel/handover/AIDL 双路径已清除。
- **P5 收口（2026-11-29）**：① **bindgen 运行时模板漂移已消**——`bindgen_check.py` 对 6 个生成物（含 `bridge_runtime.go`、`throne_ffi.dart`）重生成后逐字节比对检出文件通过，模板与 overlay 已一致；② **第二 owner 面已收敛**——Kotlin 侧不再持有实例：删除 `CoreHost.newInstance`/`CoreStartOptions`、`CoreRuntime.running`/`attachRunning`/`detachRunning`、`TestEngine.onRunningClosed`，以及从未接线的 `DeferredRuleSets.afterStart/retry`（Dart `kernel_service` 负责 box 起来后的 rule-set 重试）。现在实例只由 Dart `kernel_worker` 通过 FFI 创建，`lastInstance` 是唯一 live-box 解析点；test-current 只用 `ProfileManager.runningProfileId()` 传入 profile id。

## P6（2026-11-18）：内核移入独立 service Flutter engine

Bettbox 的 core 常驻 service engine，UI engine 只重连 IPC；Throne 之前把 core 放在 UI engine 的 worker isolate，靠 Kotlin 持有 handle 跨 engine 接管，Dart 侧 action/订阅/会话状态无法跨死亡保留。P6 改为同进程双 engine：

- `ServiceEngineManager` 创建 headless engine（**v4.14.0-pre.65 起为独立 `FlutterEngine`，不再经 `FlutterEngineGroup` spawn**：group spawn 走 `Dart_CreateIsolateInGroup`，两引擎同 isolate group 共享堆与组级 STW GC，服务引擎启动期的大配置解码会让 UI isolate 停帧——FlClash 内核在 Kotlin/Go，从不占用 UI 堆），入口 `serviceMain`，由 `BaseService.startProxy` 启动；tile/widget/开机/always-on 通过 `quick`/`boot` 参数静默启动。跨 engine 的 `IsolateNameServer` 由 `DartVMRef` 持有（VM 级），独立组不影响 IPC。**pre.88 补上线程那一半**：Android embedder 的 `merged_platform_ui_thread` 默认 `kEnabled`（`common/settings.h`），在 main 线程创建的引擎其 Dart isolate 就跑在 main 线程——独立引擎只分离了 isolate group/堆，内核的同步 FFI 启动仍会吃帧；现根 isolate 只留通道，`KernelService`/FFI 搬进引擎内 spawned 的 `kernelWorker`（独立 VM 线程，仍在原 isolate group）。
- `serviceMain` 持有 `KernelService` + `KernelWorker` + `ThroneKernel`（唯一 FFI 所有者），通过 `IsolateNameServer` 暴露 `flrone.service` 端口；UI 侧 `KernelProxy` 用 `{id,method,data}` / `{id,result}` / `{type:'event'}` 信封请求与收事件。
- 平台桥分两套：UI engine 保留 `io.flrone/box`；service engine 只挂 `io.flrone/service`（~15 个内核方法），方法体抽到 `KernelServiceActions` 单份实现。
- service engine 启动后自动 `startService()`（从持久化选择构建并启动核心）；UI 通过 dashboard 状态事件自动 `KernelProxy.connect()`，UI engine 重建只重连、不重启内核。

> 后记（2026-12-02）：单引擎切换后 `serviceMain`/`ServiceBridge`/`KernelProxy` 已物理删除，`KernelService` 在 UI 引擎内运行并通过进程级 `NativeCoreOwner` adopt 内核；`io.flrone/service` 通道不复存在。
- 删除内核所有权双路径：`ffi.mode`、`handOver`、`adoptHandle`/`closeAdoptedCore`、`ffi.handle`、`handoverPending`/`adoptService`/`abandonHandover`、worker `adoptInstance`。`FlroneKernel.ffiMode` **不**由 service engine 启动前置为 true（引擎存在不等于 FFI 驱动已附）——现仅由 Dart 在 kernelWorker 真正 attach 成功后推回的 `driver.ready` 置位，避免「幽灵驱动」窗口里速率被关、所有内核操作空转。
- P5 同批收窄：C ABI typed 导出 **427 → 34**（`tools/bindgen/live_exports.txt` 头部的 `# Total live exports: 34` + `prune_exports.py`），三方门禁按白名单双向校验。

**清理已完成（P6 收尾 / Phase B / P12）**：~`app/src/main/aidl/**`~、`SagerConnection`/`ICoreService`/`ISagerNetService`、服务侧 `ProxyInstance`/`TrafficLooper` 的非 FFI 分支均已删除——仓库不再有 `.aidl` 文件，`ICoreService` 零引用，`CoreService` 退为纯前台服务宿主（`onBind` 返回 null）。widget/tile/shortcuts、订阅、测试会话（→ `TestEngine`）与 WARP（→ `WarpRegistration`）全部进程内直调；内核在独立 service Flutter engine 中由 Dart 独占（`ServiceEngineManager`/`KernelService`/`ThroneKernel`），UI 仅经 `IsolateNameServer` IPC 重连。

**仍出现的同名字符串（均为注释或活代码，不是待删残留）**：`SagerConnection`/`ISagerNetService`/`ProxyInstance`/`TrafficLooper` 只在历史对照注释里出现（`FlroneBridge`、`BaseService`、`AutoSelectorClient`、`LiveStats` 等）；`CoreRuntime` 是活的日志/工作目录/运行状态工具；`DeferredRuleSets.afterStart` 仍由服务启动路径使用（远端规则集延迟下载），属保留集。P12 另删除了内核所有权交接的最后一个 JNI 残桩 `Core.closeInstance`（`throne_Instance_close` 保留，Dart 在用），以及备份写侧的 Kotlin 死代码（`BackupRestore.kt`、`SqlRows.kt`、`ThrBackup.write/androidMeta/Payload.FromFile`）。

**Phase B 已完成（AIDL 同进程直调）**：widget/tile/shortcuts（Phase A）、订阅（`SubscriptionClient`/`SubscriptionQueue`）、测试会话（`TestSessionClient` → `TestEngine`，进程内 `TestSessionListener` 主线程分发）与 WARP（`WarpClient` → `WarpRegistration`/`QuicSignature`，IO 直调）全部脱离 `ICoreService`。`CoreServiceClient`、`CoreService` 的 AIDL stub 与 `ICoreService.aidl` / `ISubscriptionCallback.aidl` / `ITestSessionCallback.aidl` 已删除；`CoreService` 退为纯前台服务宿主（`onBind` 返回 null，由 `CoreForeground` 启停）。`ISagerNetService` / `SagerConnection` 及 `ISagerNetServiceCallback` 不属于本轮，保留（连接态/ServiceBridge）。后记：Kotlin 的 `SubscriptionQueue`/`SubscriptionClient` 后被 ADR 0008 删除，订阅队列现归 Dart 所有（`subscription_runtime.dart`）。

## 后果与风险

**正面**：去掉 gomobile/JDK17/gobind/AAR 缓存整条构建链；桥接面从 425 导出/20 回调收敛到约 26 个实际调用/4 槽；Kotlin 平台职责一份实现；核心升级不再需要重生成整个 Java 面。

**风险**：
- 平台回调合并改变并发/异常语义（DNS 交换、通知、接口监控）；必须按域回归，不能只看编译。
- Kotlin 去 gobind 是跨 26 文件的机械+语义迁移，容易出现 `Instance` 句柄生命周期错误；`Func` 是最后一个 gobind 依赖，必须先替换。
- c-shared 构建的 CI/F-Droid/签名/16 KB/ABI 需要重跑整条发布链；`libthrone.so` 体积不会因此下降（协议引擎为主）。
- 回滚：P3 之前保留 AAR 路径；P2/P3 每步独立 PR，出现回归回到上一期。

## 明确不做

- 不换 Mihomo，不复制 Bettbox 的核心 fork 模型。
- 不重写出站协议模型/订阅/备份数据层；Room 权威边界继续有效。
- 不为了“对齐”删除 `symbol_audit`/`action_contract`/`channel_audit` 门禁；只按新契约收窄。
- 不在 P1–P5 内改状态管理框架/双 Flutter engine（ADR 0002 决策 8 的其余部分另议）。P6 只做 engine 拆分，Riverpod/状态树迁移仍不在范围内。
