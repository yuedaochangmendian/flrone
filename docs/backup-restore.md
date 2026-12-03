# 备份容器与恢复链路的内存纪律（S-07）

状态：登记（4.18.1 数据安全批次建立）。本文是 `.thrbackup` / WebDAV 备份容器**内存上限契约**与恢复链路**峰值形状**的登记处：哪些上限已在树中、残余的二次持有在哪、零拷贝的设计方向是什么。写序与原子性见 `docs/atomic-write-protocol.md`（含 D-10 §5.2 的 route 文档残余窗口），传输不变量见 `docs/transport-invariants.md`。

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

## 2. 恢复链路的峰值形状（残余登记）

远程恢复（`webdav_api.dart` `webdavRead`）当前链路：

```
download 缓冲（≤64 MiB） → thrnDecode（Dart 解容器：index/database/ui）
  → 信封 'thr': base64Encode(bytes)（约 85 MiB 字符串）
  → Kotlin backup.restore 再解码一次
```

同一载荷在边界上被持有**三次**（原始 bytes、base64 字符串、宿主侧解码 bytes）：64 MiB 上限把最坏峰值从"数百 MB"压到约 64 + 85 + 64 MiB（再加容器内部结构拷贝），普通设备可承受，低内存设备仍紧。本地 `.thrbackup` 恢复同样整包 `thrnDecode` 后分片交给宿主（`services/backup_write/restore.dart`）。

这就是 S-07 的残余：**下载/传输面已收紧，恢复链路仍是 base64 二次持有**（REM 批次登记，原文见 `E:\dsh\remediation\flrone-2026-12-03\fix\REM\sec-p3.md` §"残余"）。

## 3. 设计方向：零拷贝 / 降低峰值（4.18.1 B3 落地；合并后随实现更新本节）

- **目标形态是路径传递 + 宿主流式恢复**：Dart 把下载好的容器文件**路径**交给宿主（spill 文件 / documents 路径），`backup.restore` 由宿主直接读文件、流式解码，Dart 不再为信封做 base64，也不再为解码持有整包字节——边界上只剩一个路径字符串，峰值回到"磁盘上一个文件 + 宿主解码中的单份缓冲"。
- 这是一次跨语言 wire 契约变更（`backup.restore` / `backup.open` 的信封形状），必须 Dart/Kotlin 同轮改并跑 `action_contract` / `channel_audit` / `ffi_regression_test`；恢复确认页的预览（组名/节点计数）走 index + ui 元数据的轻量路径，不需要整包字节参与。
- 分步走的降峰值中间态（若协议改造拆轮）：去掉 base64（bytes 直走 spill/FFI）、`thrnDecode` 后尽早释放原始 bytes 引用、预览复用同一次解码的产物而不是再解一遍。
- 无论走到哪一步，§1 的上限契约不变，只收紧不放宽；宿主侧 64 MiB 容器上限是兼容面（换钥/升级路径依赖它的稳定语义）。
