# 文档原子写协议（统一规范）

状态：生效（WS-P2-09 / D-01 / D-04 / GO-09 落地后）。本文是 `settings.json`、`markers.json`、`host_facts.json`、`profiles.json`、`profile_selection.json`、`global_route_rules.json` 六份权威 JSON 文档的**唯一**写纪律来源；各语言实现必须与本文一致，差异只能 narrower，不能 wider。

## 1. 不变量

1. **temp + rename，绝不回退就地写**：先写 `<target>.<unique>.tmp`，再原子 rename 到目标。rename 失败必须把错误抛给调用方（目标保持逐字节完好），禁止 fallback 直接写目标——那是截断权威副本的唯一途径。
2. **fsync 顺序固定**：`sync(temp 文件字节) -> rename -> sync(父目录)`。字节先落盘再发布名字，最后把目录项落盘（GO-09：ext4 上 `fsync(file)+rename` 仍可能丢 rename）。
3. **失败清理**：rename 失败后删除残留 temp；进程在 temp 与 rename 之间被杀留下的 `*.tmp` 由启动清理回收（Go `Setup → cleanupDocumentTemps`；Kotlin/Dart 的 temp 命名带 nanoTime/microseconds，由下次写覆盖复用）。
4. **观察写 + `$path.lock`**：同一文档存在两个进程内写者时（目前仅 `profile_selection.json`），读-比较-写全程持 `$path.lock`（原子独占创建），比较在**锁内**重读磁盘。
5. **单写者登记**：见 ADR 0008 数据所有权表；`profile_selection.json` 的 headless 首次启动写是唯一登记例外，且必须走第 4 条协议。

## 2. 各语言实现与保证

| 语言 | 文件 | temp 字节落盘 | rename | 父目录 fsync | 测试 seam |
| --- | --- | --- | --- | --- | --- |
| Kotlin | `bridge/DocumentAtomicWrite.kt` | `FileChannel.open(WRITE).force(true)`（注意：`FileOutputStream(file)` 会截断，禁用） | NIO `ATOMIC_MOVE+REPLACE_EXISTING`（`move` 可注入） | `FileChannel.open(dir, READ).force(true)`，best effort（部分 FS 拒绝目录 fsync，失败不使写入失败） | `move` / `syncFile` / `syncDirectory` |
| Go | `core/mobile/route_store.go` | `temp.Sync()`（`syncDocumentFile`） | `os.Rename`（`renameDocument`） | `os.Open(dir)+Sync()`（`syncDocumentDir`），best effort | 同名三个包级变量 |
| Dart | `data/configuration_store.dart`、`services/route_documents.dart` | `writeAsString(..., flush: true)` / `writeAsStringSync(..., flush: true)` | `rename(Sync)` | **无 dart:io API**，平台限制，不实现 | 暂无（fs seam 为 `ConfigurationStoreFs`；route_documents 直接用 dart:io） |

- Dart `ConfigurationStoreFs.withExclusiveLock` 是 `$path.lock` 的参考实现：5 s 重试上限、10 ms 步长、10 s 陈旧锁回收（按 mtime）、锁不可用时降级为无锁执行。Kotlin `bridge/SelectionDocumentLock.kt` 使用相同参数。
- 掉电窗口：`sync(file)` 之后、`rename` 之前的崩溃 → 旧文档完好 + 残留 temp（启动清理）；`rename` 之后、`sync(dir)` 之前的崩溃 → 极端情况下 rename 可能不持久（目录 fsync 尽力降低概率）；**任何**窗口都不允许出现半写目标文件。
- `SettingsJsonStore` 对"空且未标记"文档按损坏处理重写为空文档（D-01 的历史后果）：本协议保证 rename 前字节已落盘后，该窗口不再产生零长度文档。

## 3. 写者清单（2026-12）

| 文档 | 写者 | 协议 |
| --- | --- | --- |
| `settings.json` / `markers.json` / `host_facts.json` | Kotlin `SettingsJsonStore` / `HostFactsStore` / `BootGate.mirror` | DocumentAtomicWrite（fsync 纪律） |
| `profiles.json` | Dart `ConfigurationStore`（owner） | temp+flush+rename，`_synchronized` 串行 |
| `profile_selection.json` | Dart `ProfileSelectionDocument.writeObserved`；无 UI 时 `NativeConfigBuild.writeSelection`（登记例外） | `$path.lock` + 锁内比较 + 观察写 |
| `global_route_rules.json` | Go `writeDocument` | fsync 纪律 + Setup 清理 temp |

## 4. 验证

- JVM：`DocumentAtomicWriteTest` 断言 `sync-file -> move -> sync-dir` 调用序与失败路径不 sync 目录；`NativeConfigBuildTest` 断言 headless 写在锁内复查 owner、不覆盖更新的 UI 选择、等待既有锁。
- Go：`route_store_test`（`route_crud_test.go`）断言 `sync-file -> rename -> sync-dir` 调用序与 stale temp 清理。
- Dart：`configuration_store_test` / `route_documents_test` 覆盖 rename 失败不留半写目标（Dart 无目录 fsync，见上表）。
