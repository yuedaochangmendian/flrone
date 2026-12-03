# 文档原子写协议（统一规范）

状态：生效（WS-P2-09 / D-01 / D-04 / GO-09 落地后）。本文是 `settings.json`、`markers.json`、`host_facts.json`、`profiles.json`、`profile_selection.json`、`global_route_rules.json` 六份权威 JSON 文档的**唯一**写纪律来源；各语言实现必须与本文一致，差异只能 narrower，不能 wider。

## 1. 不变量

1. **temp + rename，绝不回退就地写**：先写 `<target>.<unique>.tmp`，再原子 rename 到目标。rename 失败必须把错误抛给调用方（目标保持逐字节完好），禁止 fallback 直接写目标——那是截断权威副本的唯一途径。
2. **fsync 顺序固定**：`sync(temp 文件字节) -> rename -> sync(父目录)`。字节先落盘再发布名字，最后把目录项落盘（GO-09：ext4 上 `fsync(file)+rename` 仍可能丢 rename）。
3. **失败清理**：rename 失败后删除残留 temp；进程在 temp 与 rename 之间被杀留下的 `*.tmp` 由启动清理回收（Go `Setup → cleanupDocumentTemps`；Kotlin/Dart 的 temp 命名带 nanoTime/microseconds，由下次写覆盖复用）。
4. **观察写 + `$path.lock`**：同一文档存在两个进程内写者时（目前仅 `profile_selection.json`），读-比较-写全程持 `$path.lock`（原子独占创建），比较在**锁内**重读磁盘。
5. **单写者登记**：见 ADR 0008 数据所有权表；`profile_selection.json` 的 headless 首次启动写是唯一登记例外，且必须走第 4 条协议。
6. **不参与锁的第二写者用 compare-and-publish**：`global_route_rules.json` 的日常写者是 Go 内核，它不在任何 Dart 锁里；备份恢复作为特权整表替换写者不做 `$path.lock`（阻止不了内核），而是先 stage 载荷、再在发布前重读目标 revision，base 变了就按新 base 重 stage（§5.2）。

## 2. 各语言实现与保证

| 语言 | 文件 | temp 字节落盘 | rename | 父目录 fsync | 测试 seam |
| --- | --- | --- | --- | --- | --- |
| Kotlin | `bridge/DocumentAtomicWrite.kt` | `FileChannel.open(WRITE).force(true)`（注意：`FileOutputStream(file)` 会截断，禁用） | NIO `ATOMIC_MOVE+REPLACE_EXISTING`（`move` 可注入） | `FileChannel.open(dir, READ).force(true)`，best effort（部分 FS 拒绝目录 fsync，失败不使写入失败） | `move` / `syncFile` / `syncDirectory` |
| Go | `core/mobile/route_store.go` | `temp.Sync()`（`syncDocumentFile`） | `os.Rename`（`renameDocument`） | `os.Open(dir)+Sync()`（`syncDocumentDir`），best effort | 同名三个包级变量 |
| Dart | `data/configuration_store.dart`、`services/route_documents.dart` | `writeAsString(..., flush: true)` / `writeAsStringSync(..., flush: true)` | `rename(Sync)` | **无 dart:io API**，平台限制，不实现 | 暂无（fs seam 为 `ConfigurationStoreFs`；route_documents 直接用 dart:io） |

- Dart `ConfigurationStoreFs.withExclusiveLock` 是 `$path.lock` 的参考实现：5 s 重试上限、10 ms 步长、10 s 陈旧锁回收（按 mtime）、锁不可用时降级为无锁执行。Kotlin `bridge/SelectionDocumentLock.kt` 使用相同参数。
- 陈旧锁回收不是裸 `delete`（ATOM-2）：`mtime` 判定陈旧后先把锁文件 **rename 到只有本次调用知道的唯一名字**（rename 原子：要么搬走的正是刚 stat 的那个文件，要么路径已空、什么也不回收），再对搬走的文件复核一次 mtime；若它其实是新 owner 刚建的锁，就把锁名**放回**——用获取方同一个原子独占创建（Kotlin `File.createNewFile`、Dart `create(exclusive: true)`；API 1 / 无 NIO，绝不替换第三个写者的锁）——然后删除自己搬走的副本。这样"检查-删除"竞态不会删掉**活** owner 的锁。两侧同型（Kotlin `bridge/SelectionDocumentLock.kt`、Dart `IoConfigurationStoreFs`），Dart 侧 `takeForReap` 是测试 seam（默认 `renameTake`），锁定名语义不变：锁文件为空，**存在性 + mtime 就是它的全部状态**。
- **释放侧仍是裸 `delete`（已登记残余）**：若 `action()` 持有锁超过 10 s，回收方可能已把锁取走、新 owner 重新占名，此时释放的 delete 会删掉活锁。收紧需要锁文件内写入 owner token（compare-and-delete），是跨语言协议变更（Kotlin 目前也写空文件），须与 ADR 0008 一起改；用 mtime 比对代替会在低精度文件系统上既漏又误。
- 掉电窗口：`sync(file)` 之后、`rename` 之前的崩溃 → 旧文档完好 + 残留 temp（启动清理）；`rename` 之后、`sync(dir)` 之前的崩溃 → 极端情况下 rename 可能不持久（目录 fsync 尽力降低概率）；**任何**窗口都不允许出现半写目标文件。
- `SettingsJsonStore` 对"空且未标记"文档按损坏处理重写为空文档（D-01 的历史后果）：本协议保证 rename 前字节已落盘后，该窗口不再产生零长度文档。

## 3. 写者清单（2026-12）

| 文档 | 写者 | 协议 |
| --- | --- | --- |
| `settings.json` / `markers.json` / `host_facts.json` | Kotlin `SettingsJsonStore` / `HostFactsStore` / `BootGate.mirror` | DocumentAtomicWrite（fsync 纪律） |
| `profiles.json` | Dart `ConfigurationStore`（owner） | temp+flush+rename，`_synchronized` 串行 |
| `profile_selection.json` | Dart `ProfileSelectionDocument.writeObserved`；无 UI 时 `NativeConfigBuild.writeSelection`（登记例外） | `$path.lock` + 锁内比较 + 观察写 |
| `global_route_rules.json` | Go `writeDocument`（日常）；Dart `RouteDocuments.restore`（备份恢复的特权整表替换） | Go：fsync 纪律 + Setup 清理 temp；Dart：temp+flush+rename + 发布前重读 revision（§5.2） |

## 4. 验证

- JVM：`DocumentAtomicWriteTest` 断言 `sync-file -> move -> sync-dir` 调用序与失败路径不 sync 目录；`NativeConfigBuildTest` 断言 headless 写在锁内复查 owner、不覆盖更新的 UI 选择（含 60 s 漂移窗口，ATOM-1）、等待既有锁；`SelectionDocumentLockTest` 断言陈旧锁回收与"取锁期间被重新创建的活锁不被删除"（ATOM-2）。
- Go：`route_store_test`（`route_crud_test.go`）断言 `sync-file -> rename -> sync-dir` 调用序与 stale temp 清理。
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

- 位置：`flutter/lib/services/route_documents.dart`（`writeTable` 的发布前重读）与 `buildScript/core-patch/core/mobile/route_store.go`（`writeDocument`、`routeStoreMu`）。
- 场景：`global_route_rules.json` 的日常写者是 Go 内核，`routeStoreMu` 只串行本进程的 Go goroutine；备份恢复是唯一的特权整表替换写者，二者没有共享锁。旧实现按"读 base → 写 base+1"执行，若内核在读取与 rename 之间保存了一次（写入 base+1），恢复会**复用**同一 revision：编辑器若在该窗口加载到 base+1，其 patch 会被接受并落到恢复后的行上。
- 收敛路径（已落地）：载荷先 stage 并 flush 落盘，**发布前**在同一临界区重读目标 revision——base 未变才 rename；变了就按新 base 重新 stage，最多 3 次，之后以最新可见 base+1 落盘，保证 revision 始终单调前进。
- 残余窗口：内核在"最后一次重读"与"rename"之间再写一次时，那次写入的行仍会被整表替换丢弃（restore 的既定语义），且 revision 与内核那次相同——窗口是一次 rename 的时长，且需要编辑器恰在此窗口加载文档；不构成用户可见回归。
- 收紧方向（设计登记，4.18.1 数据安全批次 B3 处理；落地后随实现更新本条）：彻底消除残余窗口需要**内核参与同一把锁**——restore 发布前以与 `routeStoreMu` 共享的临界区（或内核侧的 publish/commit 接口）串行"内核最后一次写 ↔ rename"，属 ADR 0008 之上的跨语言协议变更（Go `route_store.go` 与 Dart `route_documents.dart` 同轮改），不是 Dart 单侧可完成的收紧；在此之前的兜底仍是本节的 compare-and-publish（单调 revision），窗口宽度不变。
