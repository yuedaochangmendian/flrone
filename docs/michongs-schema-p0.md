# MiChongs / sbextend 专用 schema（P0）：字段清单对照

- 资产（commit 主体）：`flutter/assets/schema/sing-box.michongs.json`（116 `$defs`，551,870 B，sha256 `8e22e2c1…`；additionalProperties=allow，见第十节）
- 生成器/补丁脚本：`tools/gen_michongs_schema.py`
- 生成报告：`flutter/assets/schema/sing-box.michongs.report.json`
- 基础 schema：sbextend fork 的 `make schema` 直出 `E:/hu/Temp/kernel-port/sbextend-schema.json`（111 `$defs`，536,034 B，sha256 `a896fbf5…`）
- 默认 ext schema（唯一受版本控制者）：`flutter/assets/schema/sing-box.json` —— **未改动**，sha256 `e5a118dc5fb6aad5767a6311f091f612ba9ee325b97a00129c6c7f1286c6bbf8`（217,949 B）。

> **关于 `app/src/main/assets/schema/`**：该目录被 `.gitignore` 第 19 行整目录忽略（`/app/src/main/assets/schema/`），是 CI/构建期产物，**不入库**。因此 `app/src/main/assets/schema/sing-box.michongs.json` 只是本机写出的构建期 mirror，不可作为入库/审计依据；真正入库的资产是上面的 flutter 路径。同理 app 侧的 `sing-box.json` 也是生成物，没有稳定的“已提交 sha256”——**ext 的权威 sha256 只看 flutter 路径 `e5a118dc…`**（修正：旧文档误称两个 ext 路径 sha 相同）。

## 一、来源与复现

| 项 | 值 |
|---|---|
| 内核 fork | `github.com/yuedaochangmendian/sbextend`（`v1.15.0-alpha.16-michongs.2`，throneproj alpha.16 为基，移植 reality/xhttp/encryption，另加 juicity + kcp，保留 systemdns/warpmasque） |
| 基础 schema 生成命令 | `go run -trimpath -ldflags "$(cat release/LDFLAGS)" --tags "$(cat release/DEFAULT_BUILD_TAGS_OTHERS)" ./cmd/sing-box schema -o E:/hu/Temp/kernel-port/sbextend-schema.json`（在 fork 内只读执行，输出在仓库外，fork 树保持 clean） |
| 生成器 | `tools/gen_michongs_schema.py` |
| 产物 | `sing-box.michongs.json`（116 `$defs` = 111 base + 5 新增：XHTTPRange / V2RayXHTTPXmuxOptions / V2RayXHTTPOptions / V2RayXHTTPDownloadOptions / V2RayKCPOptions） |
| 复现命令 | `python tools/gen_michongs_schema.py --base E:/hu/Temp/kernel-port/sbextend-schema.json --out flutter/assets/schema/sing-box.michongs.json --mirror app/src/main/assets/schema/sing-box.michongs.json --report flutter/assets/schema/sing-box.michongs.report.json` |

生成器在 fork 直出 base 上**只手工补两类生成器缺口**（`V2RayTransportOptions.DescribeSchema` 硬编码 5 个内建变体，既不查插件注册表也不列 KCP）：
1. **xhttp** —— 插件 transport，`option/v2rayxhttp.go`；
2. **kcp / mkcp** —— 内建 transport，`option/v2ray_transport.go` 的 `V2RayKCPOptions`（类型常量 `V2RayTransportTypeKCP="mkcp"`、别名 `"kcp"`）。

其余一切（juicity、reality、vless-encryption、ext 既有协议）均直接来自 fork 生成物，脚本只做断言，不臆造。

## 二、xhttp（手工补，生成器缺口）

在 `$defs/V2RayTransport.oneOf` 追加 `type = xhttp` 变体；新增 `$defs/XHTTPRange`、`V2RayXHTTPXmuxOptions`、`V2RayXHTTPOptions`、`V2RayXHTTPDownloadOptions`。字段与 `option/v2rayxhttp.go` 逐字段一致。

### 2.1 顶层字段（32，`V2RayXHTTPOptions`）

| # | 字段 | 类型 |
|---|---|---|
| 1 | host | string \| string[] |
| 2 | path | string |
| 3 | mode | enum: auto / packet-up / stream-up / stream-one |
| 4 | headers | HTTPHeader |
| 5 | x_padding_bytes | XHTTPRange |
| 6 | x_padding_obfs_mode | boolean |
| 7 | x_padding_key | string |
| 8 | x_padding_header | string |
| 9 | x_padding_placement | string |
| 10 | x_padding_method | string |
| 11 | uplink_http_method | string |
| 12 | session_placement | string |
| 13 | session_key | string |
| 14 | session_id_table | string |
| 15 | session_id_length | XHTTPRange |
| 16 | seq_placement | string |
| 17 | seq_key | string |
| 18 | uplink_data_placement | string |
| 19 | uplink_data_key | string |
| 20 | uplink_chunk_size | XHTTPRange |
| 21 | no_grpc_header | boolean |
| 22 | no_sse_header | boolean |
| 23 | sc_max_each_post_bytes | XHTTPRange |
| 24 | sc_min_posts_interval_ms | XHTTPRange |
| 25 | sc_max_buffered_posts | integer |
| 26 | sc_stream_up_server_secs | XHTTPRange |
| 27 | server_max_header_bytes | integer |
| 28 | xmux | V2RayXHTTPXmuxOptions |
| 29 | download_settings | V2RayXHTTPDownloadOptions |
| 30 | user_agent | string |
| 31 | quic_congestion | string |
| 32 | quic_up | integer (>=0) |

`XHTTPRange` 接受整数 `1000` 或 `"100-1000"` 字符串。

### 2.2 xmux（`V2RayXHTTPXmuxOptions`，6 字段）

max_concurrency、max_connections、c_max_reuse_times、h_max_request_times、h_max_reusable_secs（均 XHTTPRange）、h_keep_alive_period（integer，秒）。

### 2.3 download_settings（`V2RayXHTTPDownloadOptions`，上下行分离）

= `enabled`(bool) + `ServerOptions`(server, server_port) + `tls`(→ OutboundTLSOptions) + 该 fork 的 `DialerOptions`(23 字段) + 完整 `V2RayXHTTPOptions`(32 字段) = **59 字段**（旧 MiChongs base 的 dialer 有 25 字段时是 61；sbextend fork 的 DialerOptions 只有 23 字段、无 tcp_keep_alive_count/udp_gso/resolve_on_detour/tcp_concurrent，故为 59——以 fork 实际类型为准）。

## 三、KCP / MKCP（手工补，生成器缺口）

来源 Go 类型 `option/v2ray_transport.go` 的 `V2RayKCPOptions`。新增 `$defs/V2RayKCPOptions`，并在 `$defs/V2RayTransport.oneOf` 追加 **两个** 变体：`type=mkcp`（规范名 `V2RayTransportTypeKCP="mkcp"`）与 `type=kcp`（别名 `V2RayTransportTypeKCPAlias="kcp"`），二者字段相同。

| 字段 | 类型 |
|---|---|
| mtu | integer (uint32) |
| tti | integer (uint32) |
| uplink_capacity | integer (uint32) |
| downlink_capacity | integer (uint32) |
| congestion | boolean |
| read_buffer_size | integer (uint32) |
| write_buffer_size | integer (uint32) |
| header_type | string |
| seed | string |

（uint32 在 schema 中表示为 `integer, minimum 0, maximum 4294967295`。）

## 四、juicity（fork 直出，脚本断言）

`V2RayTransport` 无关；juicity 作为协议出现：Outbound `type=juicity`、Inbound `type=juicity`，`$defs/JuicityUser` 存在。

## 五、reality（fork 直出，脚本断言）

| 定义 | 字段 |
|---|---|
| OutboundRealityOptions | key_share（enum hybrid/classical）、mldsa65_verify、version |
| InboundRealityOptions | mldsa65_seed、key_share（enum hybrid/classical）、fallback（→ InboundRealityFallbackOptions） |
| InboundRealityFallbackOptions | enabled、server、server_port、timeout、qos、max_conn |

## 六、vless encryption（fork 直出，脚本断言）

| 变体 | 字段 |
|---|---|
| Outbound `type=vless` | encryption（string） |
| Inbound `type=vless` | decryption（string） |

> 注：sbextend fork 的 inbound vless 未移植 `proxy_protocol` / `proxy_protocol_accept_no_header`，故 schema 也不包含（不臆造）。

## 七、明确**不**包含（fork 未实现，禁止过度宣称）

以下协议 fork 均未实现，base 本就没有，脚本 `verify()` 会断言其**不得出现**（防止资产与内核错配）：

`anyx`、`quicx`、`nowhere`、`easytier`、`smart`、`smart-loadbalance`、`smart-region`。

> 说明：`tailcat`、`cloudflared`、`masterdns`、`dnstt`、`mieru`、`trusttunnel`、`auto-selector`、`masque` 等属于 ext/throneproj 既有能力，fork 保留，故 schema 含之——与上面“未实现”清单无关。systemdns/warpmasque 是内部实现，schema 无需表达。

## 八、状态汇总

| 区块 | 来源 | 处理 |
|---|---|---|
| xhttp（32 + xmux 6 + download_settings 59） | Go 结构手写 | ✅ 手工注入 |
| kcp / mkcp（9 字段 × 2 别名） | Go 结构手写 | ✅ 手工注入 |
| juicity（in/out + JuicityUser） | fork 生成物 | 断言存在 |
| reality（out/in/fallback） | fork 生成物 | 断言存在 |
| vless encryption / decryption | fork 生成物 | 断言存在 |
| anyx/quicx/nowhere/easytier/smart* | fork 无 | 断言缺失 |

## 九、验收与验证

- JSON 合法：`python -c "import json;json.load(open('flutter/assets/schema/sing-box.michongs.json',encoding='utf-8'))"`
- `$ref` 全解析：生成器/校验脚本遍历全部 `$ref`，0 未解析。
- 结构断言：`V2RayTransport` 变体 = `[http, ws, quic, grpc, httpupgrade, xhttp, mkcp, kcp]`（8 个）；`V2RayXHTTPOptions` 32、`V2RayXHTTPXmuxOptions` 6、`V2RayXHTTPDownloadOptions` 59、`V2RayKCPOptions` 9。
- 特征断言：juicity（in+out+JuicityUser）、kp（mkcp+kcp）、xhttp、reality（out/in/fallback）、vless encryption/decryption 全部存在；anyx/quicx/nowhere/easytier/smart* 全部缺失。
- ext 未改动：`flutter/assets/schema/sing-box.json` sha256 前后一致 `e5a118dc…`。
- fork 树：t23 只读（base 在 fork 目录外、源码只读），未写入 fork；fork 工作树若有移植中的改动属内核工作，与本次无关。

## 十、additionalProperties 策略（允许未知字段，t45）

针对 t42/import-class-audit M1：闭集 `additionalProperties:false` 会把内核可接受、但 schema 尚未建模的字段判为非法并限制补全。生成器现在支持未知字段策略，默认取 **allow**：

- **默认 `--additional-properties=allow`**：把 schema 内所有布尔 `additionalProperties:false`（本次 223 处）与 `unevaluatedProperties:false`（4 处）改为 `true`，即**允许 schema 未建模的字段**；已知字段的 `type` / `enum` / `pattern` / `minimum` / `maximum` / `required` 仍严格校验，`$ref` 不变。
- 目的：内核可接受、但 schema 未跟上（升级/上游特性）的字段不再被编辑器或下游 JSON Schema 校验拒绝；schema 只对“已知字段”做类型约束，不再把“未知字段”作为拒绝依据（宽进严出）。
- 编辑器行为：`SchemaValidator` 在 `unknownKeysAsWarnings=true`（app `relaxations` 默认）下，若对象仍是闭集会把未建模字段显示为 **warning**；本资产改为放行后，未建模字段**不再产生任何 issue（更不会 error）**——即“允许未知字段”策略。若确需“告警而非放行”，用 `--additional-properties=strict` 重新生成（保留闭集，编辑器显示 warning 而非 error）。
- 复现：`python tools/gen_michongs_schema.py --base E:/hu/Temp/kernel-port/sbextend-schema.json --out flutter/assets/schema/sing-box.michongs.json --mirror app/src/main/assets/schema/sing-box.michongs.json --report flutter/assets/schema/sing-box.michongs.report.json`（默认 allow）；`report.json` 记录 `additional_properties_policy` 与 `additional_properties_relaxed`。
- 校验：JSON 合法；`$ref` 0 未解析；`additionalProperties:false` 0、`unevaluatedProperties:false` 0；含未建模字段（如 `kernel_legal_but_unmodeled`）的 outbound 节点校验 **0 error**（strict 模式下为 warning 非 error）。