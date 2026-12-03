# ADR 0009 — Dart message port 的 attach / detach 生命周期

- 日期：2026-12-03
- 状态：已实现（CORE-19；ABI 34 → 35 live exports）
- 关联：ADR 0001（FFI 边界）、ADR 0004（严格 Bettbox 桥接）、ADR 0008（Kotlin-free core path）

## 背景

Go 内核向 Dart UI 引擎推送事件（log 帧、status 帧、测试进度）只有一条进程级通道：
`throne_attach_message_port(port)` 把 Dart `ReceivePort.nativePort` 记进 `messagePort`。
原实现只有 attach，没有 detach：

- `ThroneKernel.dispose()` 只 close 自己的 `ReceivePort`，Go 仍持有旧 port 并不停
  `Dart_PostCObject`；事件被 VM 静默丢弃，`sendEvent` / `sendLogFrame` 也看不出失败。
- 一个UI 引擎重建后 attach 新 port，但旧引擎的 teardown 没有“只在还是我的 port 时才清”
  的语义；若将来补一个无 token 的 detach，旧引擎销毁会误清新引擎的 port。
- 无 UI 引擎（tile/boot/always-on）阶段日志无法回到 host 文件 sink，排障只能靠 Kotlin 行。

## 决策

新增一个 C ABI 导出，并把 Dart 生命周期接上：

```c
int32_t throne_detach_message_port(int64_t port);
```

语义：

1. **token 校验**：仅当 `messagePort == port` 时清成 `-1`，并返回 1；否则返回 0 且不动
   当前 port。旧引擎的迟到 detach 因此永远不会静音替代它的新引擎。
2. **attach 仍为最后写者胜**：新引擎 attach 覆盖旧 port；detach 不排队、不阻塞。
3. **detach 后不投递**：`sendEvent` / `sendLogFrame` / `postTo` 在 `messagePort < 0`
   时直接返回；任何一次 `Dart_PostCObject` 失败只打一行告警（`portDropWarned`，
   attach 时复位），避免死 port 每事件刷日志。
4. **Dart 侧**：`ThroneKernel.dispose()` 先 `throne_detach_message_port(自己的 nativePort)`
   再关闭 `ReceivePort`；dispose 幂等，dispose 之后到达的事件/回包一律忽略
   （`_disposed`）。per-call 的 reply port 由调用方每次传入，不注册进 Go，故无需 detach。
5. **Kotlin 不参与**：message port 只有 Dart 引擎持有；Kotlin 侧（JNI）不 attach/detach，
   因此没有第二写者。

ABI 面从 34 个 live export 变为 35：`bridge_symbols.h` 两份拷贝、Go `//export`、
Dart `_lookup`、`tools/bindgen/live_exports.txt` 与 `symbol_audit.py` 三方一致；
`bindgen.py` 的 `EXTRA_EXPORTS` 与 `emit_go_runtime()` 模板同步生成，`bindgen_check.py`
保持逐字节可重生成。

## 与错误通道的边界（CORE-14 / CORE-15）

同一次生命周期修复把两条相邻契约固定下来，避免“事件/错误通道漂移”复发：

- `throne_status_snapshot` 的 panic 围栏回答 `{"alive":1,"degraded":1}` 并只写 device log，
  不进 typed error 通道；Dart 心跳把 degraded 视为“不可读”，`instanceAlive` 仍是唯一
  存活判据，因此“读竞态”不会掩盖真正停止的 box（CORE-14）。
- `throne_Instance_updateRuleSets` 在入口 `clearErr()`（一个 crossing 拥有一个错误槽），
  其 Go body 为可测的 `updateRuleSetsFor`；Dart 侧 `_checkErrReleasing` 在错误通道抛错时
  先释放已经创建的 result handle（CORE-15）。

## 结果

- UI 引擎销毁后 Go 不再向失效 port 投递；日志回到 host sink 的路径由 CORE-05 负责，
  与本 ADR 的正交。
- 引擎重建：新引擎 attach 后立即恢复推送；旧引擎的 dispose 不会影响新 port。
- 可用性：`throne_detach_message_port` 缺符号的旧 AAR 上，Dart 侧调用会抛
  `ArgumentError`（DynamicLibrary.lookup 失败）；`ThroneKernel.isAvailable` 以
  `throne_Mobile_setup` 探测，因此缺符号构建不会进入 FFI 路径。
