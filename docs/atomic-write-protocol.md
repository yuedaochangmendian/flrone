# 文档原子写协议（统一规范）

状态：生效（WS-P2-09 / D-01 / D-04 / GO-09 落地后）。本文是 `settings.json`、`markers.json`、`host_facts.json`、`profiles.json`、`profile_selection.json`、`route_object.json` 六份权威 JSON 文档的**唯一**写纪律来源；各语言实现必须与本文一致，差异只能 narrower，不能 wider。

## 1. 不变量

1. **temp + rename，绝不回退就地写**：先写 `<target>.<unique>.tmp`，再原子 rename 到目标。rename 失败必须把错误抛给调用方（目标保持逐字节完好），禁止 fallback 直接写目标——那是截断权威副本的唯一途径。
2. **fsync 顺序固定**：`sync(temp 文件字节) -> rename -> sync(父目录)`。字节先落盘再发布名字，最后把目录项落盘（GO-09：ext4 上 `fsync(file)+rename` 仍可能丢 rename）。
3. **失败清理**：rename 失败后删除残留 temp；进程在 temp 与 rename 之间被杀留下的 `*.tmp` 由启动清理回收（Go `Setup → cleanupDocumentTemps`；Kotlin/Dart 的 temp 名带 nanoTime/microseconds，每次写生成新名，从不复用，只能靠启动扫描清理）。
4. **观察写 + `$path.lock`**：同一文档存在两个进程内写者时（目前 `profile_selection.json`、以及 `route_object.json` 的内核侧与共享同一把锁的整表替换写者），读-比较-写全程持 `$path.lock`（原子独占创建），比较在**锁内**重读磁盘。
5. **单写者登记**：见 ADR 0008 数据所有权表；`profile_selection.json` 的 headless 首次启动写是唯一登记例外，且必须走第 4 条协议。
6. **不参与锁的第二写者用 compare-and-publish**：`route_object.json` 的日常写者是 Go 内核，它对每一个读-改-写临界区取同一条 `documents/route_object.json.lock`（`lockRouteObjectDocument`）；备份恢复的特权整表替换经内核 `restoreRouteObject` action 时天然在同一把 `routeStoreMu` 后面并取同一把文件锁，只有 Dart 直写回退（bus 断开时的 `RouteDocuments.restore`）仍是 compare-and-publish（§5.2 登记）。

## 2. 各语言实现与保证

| 语言 | 文件 | temp 字节落盘 | rename | 父目录 fsync | 测试 seam |
| --- | --- | --- | --- | --- | --- |
| Kotlin | `bridge/DocumentAtomicWrite.kt` | `FileChannel.open(WRITE).force(true)`（注意：`FileOutputStream(file)` 会截断，禁用） | NIO `ATOMIC_MOVE+REPLACE_EXISTING`（`move` 可注入） | `FileChannel.open(dir, READ).force(true)`，best effort（部分 FS 拒绝目录 fsync，失败不使写入失败） | `move` / `syncFile` / `syncDirectory` |
| Go | `core/mobile/route_store.go`（写）、`core/mobile/document_lock.go`（`$path.lock`） | `temp.Sync()`（`syncDocumentFile`） | `os.Rename`（`renameDocument`） | `os.Open(dir)+Sync()`（`syncDocumentDir`），best effort | 同名三个包级变量；锁另有 `documentLockNow`/`documentLockSleep`/`documentLockTake` |
| Dart | `data/configuration_store.dart`、`services/route_documents.dart` | `writeAsString(..., flush: true)` / `writeAsStringSync(..., flush: true)` | `rename(Sync)` | **无 dart:io API**，平台限制，不实现 | 暂无（fs seam 为 `ConfigurationStoreFs`；route_documents 直接用 dart:io） |

- Dart `ConfigurationStoreFs.withExclusiveLock` 是 `$path.lock` 的参考实现：5 s 重试上限、10 ms 步长、10 s 陈旧锁回收（按 mtime）、锁不可用时降级为无锁执行。Kotlin `bridge/SelectionDocumentLock.kt` 与 Go `core/mobile/document_lock.go`（D-10 §5.2 收口引入）使用相同参数——`O_CREATE|O_EXCL` 独占创建、同样的重试上限/步长/陈旧阈值、同样的 rename-take 陈旧回收与降级语义。
- 陈旧锁回收不是裸 `delete`（ATOM-2）：`mtime` 判定陈旧后先把锁文件 **rename 到只有本次调用知道的唯一名字**（rename 原子：要么搬走的正是刚 stat 的那个文件，要么路径已空、什么也不回收），再对搬走的文件复核一次 mtime；若它其实是新 owner 刚建的锁，就把锁名**放回**——用获取方同一个原子独占创建（Kotlin `File.createNewFile`、Dart `create(exclusive: true)`；API 1 / 无 NIO，绝不替换第三个写者的锁）——然后删除自己搬走的副本。这样"检查-删除"竞态不会删掉**活** owner 的锁。三侧同型（Kotlin `bridge/SelectionDocumentLock.kt`、Dart `IoConfigurationStoreFs`、Go `core/mobile/document_lock.go`），Dart 侧 `takeForReap`、Go 侧 `documentLockTake` 是测试 seam（默认 rename），锁定名语义不变：锁文件为空，**存在性 + mtime 就是它的全部状态**。
- **释放侧：Go 已收紧，Dart/Kotlin 仍是裸 `delete`（已登记残余）**：Go `core/mobile/document_lock.go` 的 `acquireDocumentLock` 释放前先 `Stat` 锁文件，核对 `os.SameFile` + mtime 与获取时一致才 `Remove`；身份或 mtime 已变（锁被回收/换 owner）就不碰这个名字。Kotlin/Dart 目前仍裸删（若持锁超过 10 s，回收方可能已把锁取走、新 owner 重新占名，释放的 delete 会删掉活锁）；收紧需要锁文件内写 owner token（compare-and-delete），属跨语言协议变更，须与 ADR 0008 一起改。
- 掉电窗口：`sync(file)` 之后、`rename` 之前的崩溃 → 旧文档完好 + 残留 temp（启动清理）；`rename` 之后、`sync(dir)` 之前的崩溃 → 极端情况下 rename 可能不持久（目录 fsync 尽力降低概率）；**任何**窗口都不允许出现半写目标文件。
- `SettingsJsonStore` 对"空且未标记"文档按损坏处理重写为空文档（D-01 的历史后果）：本协议保证 rename 前字节已落盘后，该窗口不再产生零长度文档。

## 3. 写者清单（2026-12）

| 文档 | 写者 | 协议 |
| --- | --- | --- |
| `settings.json` / `markers.json` | Kotlin `SettingsJsonStore` | DocumentAtomicWrite（fsync 纪律） |
| `host_facts.json` | Kotlin `HostFactsStore` | DocumentAtomicWrite（fsync 纪律） |
| `boot_guard.json` | Kotlin `BootGate`（`BootGate.mirror`） | DocumentAtomicWrite（fsync 纪律） |
| `profiles.json` | Dart `ConfigurationStore`（owner） | temp+flush+rename，`_synchronized` 串行 |
| `profile_selection.json` | Dart `ProfileSelectionDocument.writeObserved`；无 UI 时 `NativeConfigBuild.writeSelection`（登记例外） | `$path.lock` + 锁内比较 + 观察写 |
| `route_object.json` | Go `writeRouteObject`（日常）；Go `restoreRouteObject` action（备份恢复的特权整表替换，bus 在线时）；Dart `RouteDocuments.restore` 直写（bus 断开时的回退） | Go：fsync 纪律 + Setup 清理 temp + 每个 RMW 临界区持 `documents/route_object.json.lock`（`lockRouteObjectDocument`）；Dart 回退：temp+flush+rename + 发布前重读 revision（§5.2） |

## 4. 验证

- JVM：`DocumentAtomicWriteTest` 断言 `sync-file -> move -> sync-dir` 调用序与失败路径不 sync 目录；`NativeConfigBuildTest` 断言 headless 写在锁内复查 owner、不覆盖更新的 UI 选择（含 60 s 漂移窗口，ATOM-1）、等待既有锁；`SelectionDocumentLockTest` 断言陈旧锁回收与"取锁期间被重新创建的活锁不被删除"（ATOM-2）。
- Go：`route_store_test.go`（`TestWriteDocumentFsyncOrder`）断言通用 `writeDocument` 的 `sync-file -> rename -> sync-dir` 调用序与 stale temp 清理；`route_object_test.go` 断言 `writeRouteObject` 的同类顺序与 stale guard；`document_lock_test.go` 断言锁的互斥（并发写者零丢更新）、等待持有者、陈旧锁回收、ATOM-2 take 竞态下活锁不被删、两条降级路径，以及 route handler 的整个读-改-写临界区确实持锁（持有外来 `$path.lock` 时内核 save 不发布，外来写者释放后 revision 单调前进）。
- Dart：`configuration_store_test` / `route_documents_test` 覆盖 rename 失败不留半写目标（Dart 无目录 fsync，见上表）；`configuration_store_test` 的 `IoConfigurationStoreFs lock` 组用 `takeForReap` seam 把"判陈旧→取走"窗口里的释放 + 重建注进去，断言活锁不被删、真陈旧锁被回收且不留 `.stale-` 副本。

## 5. 最终一致性窗口登记

本节登记**不在文档写路径上**、但同样只保证"最终一致"的已知窗口。每条都必须有确定的收敛路径、且不构成用户可见回归；新增此类窗口先登记再合并（RR-1）。

### 5.1 被取消的 start 的 tun fd（RR-1，low）

- 位置：`app/src/main/java/io/nekohasekai/sagernet/bg/VpnService.kt`（`buildAndEstablish` 末尾的 `tunGeneration = NativeCoreOwner.currentGeneration()`）与 `bridge/TunTokenOwner.kt`。
- 场景：stop 落在 in-flight start 的 `startInstance` 期间时，`NativeCoreOwner.close` 把 generation 游标 +1 取消该次 reservation（T18-1），`start()` 末尾据此判定 superseded 并关闭自己打开的 core handle。但若 tun 建立发生在这条取消链路之后（`buildAndEstablish` 已 `establish()` 拿到 fd、`openTunJson` 的 `TunTokenOwner.publish` 尚未执行，`startInstance` 尚未返回），被取消 start 的 fd 仍可能短暂留在 VpnService 的 `conn` 与内核缓存（`bridgeFd`）/`TunTokenOwner` gate 中。
- 收敛路径（两者必居其一）：下一次 `startTun` 覆盖内核缓存；或该 VpnService 实例自己的 `releaseTun()`（`killProcesses` / `onDestroy`，T18-2 每实例 token）关闭 fd 并消费 gate。
- 影响：窗口极窄，不构成用户可见回归——被取消的 start 不会发布 core，内核也不会在 `startTun` 之前消费这个 fd。
- 可选收紧（本次未实施，仅登记）：被取消 start 在收尾路径上记录并清理自己 publish 的 `bridgeFd`/gate 项。

### 5.2 route 文档 restore 的 revision 比较窗口（D-10，low）

- 位置：`flutter/lib/services/route_documents.dart`（`writeTable` 的发布前重读）与 `buildScript/core-patch/core/mobile/route_object.go`（`writeRouteObject`、`routeStoreMu`、`lockRouteObjectDocument`）。
- 场景：`route_object.json` 的日常写者是 Go 内核，`routeStoreMu` 只串行本进程的 Go goroutine；没有跨进程共享锁时，整表替换写者即使发布前重读 revision，内核在最后一次重读与 rename 之间再写一次，那次写入的行仍会被整表替换丢弃，且 revision 被复用（编辑器若在该窗口加载到同一 revision，其 patch 会被接受并落到它没见过的行上）。
- **协议收口（2026-12-03，4.18.1 B3）**：Go 内核的两个 route 文档写路径（`handleSaveRouteObject` / `handleRestoreRouteObject`）的整个读-改-写临界区现在取跨进程的 `documents/route_object.json.lock`（`core/mobile/document_lock.go`），参数与 Dart `ConfigurationStoreFs.withExclusiveLock` / Kotlin `SelectionDocumentLock` 完全一致（O_EXCL 独占创建、5 s 重试 / 10 ms 步长 / 10 s 陈旧回收含 ATOM-2 rename-take、不可用时降级无锁）。`handleSaveRouteProfile` / `handleDeleteRouteProfile` 仍只取进程内 `routeStoreMu`（profile 库编辑，不触碰已选表的整表替换）。任何取同一把锁的写者与内核完全互斥——内核侧的窗口对它闭合。
- 日常恢复路径（bus 在线）不再经过 Dart 直写：`BackupRestore` 走内核 `restoreRouteObject` action，与所有内核写共享 `routeStoreMu`，天然无竞态。
- **残余窗口（登记）**：bus 断开时的 Dart 直写回退（`RouteDocuments.restore` → `writeTable`）尚未取这条 `$path.lock`——回退按 `kernel.attached == null` 只在无内核写者时运行（backup_write.dart 对此有明文注释），因此窗口在结构上不触发；唯一例外是 wedged-isolate 的 `onTimeout` 降级（isolate 卡死但 bus 仍在线）。回退写者取锁是接入协议的最后一步（纯 Dart 侧改动，锁 API 是同步 `Isolate.run` 闭包，需要 `dart:io` 的同步 sleep 或改异步签名，单独立项）；在那之前该窗口维持本节的最终一致登记：一次 rename 的时长、需要编辑器恰在此窗口加载文档，不构成用户可见回归。
