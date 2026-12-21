# 备份容器与恢复链路的内存纪律（S-07）

状态：生效（4.18.1 数据安全批次建立；S-07 零拷贝已随 t1/t2 落地，2026-12-03 评审 F1 后按实现重写 §2–§3）。本文是 `.thrbackup` / WebDAV 备份容器**内存上限契约**与恢复链路**峰值形状**的登记处：哪些上限已在树中、边界上传的是什么、残余在哪。写序与原子性见 `docs/atomic-write-protocol.md`（含 D-10 §5.2 的 route 文档残余窗口），传输不变量见 `docs/transport-invariants.md`。

## 1. 上限契约（已在树中，只收紧不放宽）

| 上限 | 值 | 位置 | 说明 |
| --- | --- | --- | --- |
| 宿主容器上限 | 64 MiB | `app/.../bridge/FlroneImports.kt`（`MAX_BACKUP_BYTES`，`backup.open` / SAF 恢复读取） | 超过宿主自身上限的容器永远无法恢复，为它付出任何内存都是纯成本 |
| WebDAV 下载上限 | 64 MiB | `flutter/lib/services/webdav_client.dart`（`maxDownloadBytes`） | S-07：256→64，**对齐宿主容器上限**而非拍脑袋的"够大"；声明长度与实收字节都检查 |
| 协议文档上限 | 16 MiB | 同上（`maxDocumentBytes`） | PROPFIND 清单与 `send` 的请求/响应体：清单是元数据不是容器，敌意服务器同样不能向 isolate 无界灌 XML/JSON |
| 宿主导入上限 | 16 MiB | `FlroneImports.MAX_IMPORT_BYTES`（订阅/配置导入；SAF 恢复边例外走 `MAX_BACKUP_BYTES`） | 容器可能超过普通导入上限，例外已登记在 `FlroneImports` 注释 |

配套纪律（S-07 已落地部分）：

- `downloadToFile` 逐块流式写盘，活跃集合是**一个 chunk**而不是整包 + 写缓冲；被拒（超限）或中断的传输在 `finally` 里先关 sink 再删残片——半写容器留给之后的恢复边去解码只会把错误推迟。
- `downloadBytes` / `send` / `propfindFolder` 在读取循环里逐块计数，敌意服务器不能靠谎报或吞掉 `content-length` 绕过上限。

## 2. 恢复链路（4.18.1 B3 落地后的实际实现）

两条生产恢复路径都**只传容器路径（`thrPath`），不做 base64 往返、不做第二次解码**：

- **SAF `backup.open` / 外部 VIEW-SEND `files.open`（宿主侧 stage）**：URI → `FlroneImports.copyCapped` 以 64 KiB 窗口流式写入私有容器文件（超限在读到那一刻拒绝并删残片，沿用 `MAX_BACKUP_BYTES` 64 MiB；非容器文本写 String 前另套 `requireTextCap` 16 MiB）→ `FlroneBackup.stageFileBlocking` 从文件流式解 THRN（`ThrBackup.read(FileInputStream, previewDb)`，database entry 由 `Reader.copy` 按 64 KiB 写盘）→ 回执 `{format, createdAt, profiles, ui, thrPath}`，**无 `thr`**。
- **WebDAV 远程恢复（Dart 侧 stage）**：`WebDavClient.downloadToFile` 流式落盘（64 MiB 上限 + 失败删残片）→ `WebDavBackupService.stage` 流式计算 SHA-256 核对索引、meta-only THRN 形状检查，任何拒绝都删 staged 文件 → `thrnDecodeFromFile(containerPath, databaseTarget: preview.db)` 流式解析（meta 常驻、database entry 按 64 KiB 流入文件、其余 entry seek 跳过）→ 预览直接在 staged 文件上开只读 SQLite（ffi 优先、host SQL 兜底）→ 信封同样只有 `thrPath`。

**恢复消费**：`restoreBackup(containerPath)` 的 `thrnDecodeFromFile` 把 database entry 直接流入 restore 自己的 `thrn-restore-*` staging 文件（旧的"解码后 writeBytes/writeAsBytesSync"整段删除）；`restorePayload` 在成功/失败后同步删除 `thrPath` 指向的文件（消费方删除语义），预览 DB 用完即删。用户放弃确认时，宿主侧残留按 6 小时 TTL、WebDAV staging 目录按下次读取 sweep 兜底，均有界。

**峰值形状**：容器永不进堆——宿主 Java 堆只剩两个 64 KiB 流窗口 + preview 游标（64 MiB 容器下约 0.1–数 MiB），Dart 侧同为 64 KiB chunk；磁盘上是一份容器文件 + staged DB。

**legacy 兼容面**：本地 JSON 备份信封（用户重选 JSON）仍走 `openJson`/`stage(bytes)` 携带 base64 `thr`，载荷受 16 MiB 文本上限约束；Dart 消费端 `thrPath` 优先、legacy `thr` 兼容。

**残余（本批后仍在）**：

- WebDAV **上传（create）**路径仍有一次 base64 往返：`backupCreate` 信封（本地 JSON 备份格式需要 `thr` base64）→ `webdavUpload` 解码 → PUT；raw-bytes 变体 + `uploadFromFile` 流式 PUT 是独立小改动，未纳入本批。
- 本地"备份"导出的 JSON 信封格式以 base64 `thr` 落盘——格式兼容面，不动。

**历史残余（已消除）**：REM 批次登记的"download bytes → `thrnDecode` → `base64Encode('thr')`（约 85 MiB 字符串）→ Kotlin 再解码"三次持有链路，随 4.18.1 B3（t1/t2）的 `thrPath` 契约消除；登记原文见 `E:\dsh\remediation\flrone-2026-12-03\fix\REM\sec-p3.md`。

## 3. 设计不变量（零拷贝已落地，4.18.1 B3）

- 边界上只传**一个路径字符串**（`thrPath`），不传容器字节：Dart 与宿主各自流式读同一份磁盘文件，内存峰值与容器大小脱钩。
- 所有权契约：`stageFile` / `stage` 成功后文件归 Dart，`restorePayload` 负责删除（成功/失败都删）；宿主侧放弃确认的残留按 6 h TTL 有界清理。
- 路由文档（`route_object.json`）是**两写者**文档：日常写者固定为 Go 内核（`writeRouteObject` / `restoreRouteObject`，持 `documents/route_object.json.lock`）；Dart `flutter/lib/services/route_documents.dart` 是已登记的 bus-offline 备份恢复直写回退（整表替换 + 发布前重读 revision）。备份容器里的表名是 `route_object`，不是已退役的 `global_route_rules`；两写者的锁/残余窗口见 `docs/atomic-write-protocol.md` §5.2。
- 失败即删残片的纪律贯穿全链（`copyCapped`、`downloadToFile`、`stage` 的拒绝路径、`thrnDecodeFromFile` 的半写 staged database）：半写容器不留给解码边。
- §1 的上限契约不变，只收紧不放宽；宿主 64 MiB 容器上限是兼容面（换钥/升级路径依赖它的稳定语义）。
- 后续方向（未纳入本批）：WebDAV create 的 raw-bytes + 流式 PUT，消除上传侧最后一次 base64 往返（§2 残余第一条）。
