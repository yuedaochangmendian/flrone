# MiChongs 专用 schema（P0）：字段清单对照

- 资产：`flutter/assets/schema/sing-box.michongs.json`（另同步 `app/src/main/assets/schema/sing-box.michongs.json`）
- 生成器/补丁脚本：`tools/gen_michongs_schema.py`
- 生成报告：`flutter/assets/schema/sing-box.michongs.report.json`
- 默认 ext schema：`flutter/assets/schema/sing-box.json` / `app/src/main/assets/schema/sing-box.json` —— **未改动**（生成前后 sha256 均为 `e5a118dc5fb6aad5767a6311f091f612ba9ee325b97a00129c6c7f1286c6bbf8`）。

> 说明：MiChongs 分支的 schema 生成器（`make schema` = `go run --tags <DEFAULT_BUILD_TAGS_OTHERS> ./cmd/sing-box schema`）本身已经会输出 reality / vless-encryption / TLS / dialer 的新字段；它**唯一不输出**的是插件型 transport `xhttp`（`V2RayTransport.DescribeSchema` 硬编码 5 种内建 transport，不查询插件注册表）。因此本 P0 真正需要手工补的只有 xhttp；其余字段由生成器产出并被脚本逐项断言存在（缺失时按 Go 类型自动补齐）。

## 一、来源与复现

| 项 | 值 |
|---|---|
| 基础 schema（生成器直出） | 由 MiChongs 分支 `make schema` 新鲜重生成（与 `E:/hu/Temp/michongs-sb/docs/schema.json` 逐字节一致，sha256 `2ae1c797…`；140 `$defs`，642,116 B，branch `xiaobaf14g-testing`，origin `https://github.com/MiChongs/sing-box.git`） |
| 生成器 | `tools/gen_michongs_schema.py` |
| 产物 | `sing-box.michongs.json`（144 `$defs`，约 654 KB；新增 4 个 xhttp 相关 `$defs`） |
| 复现命令 | `python tools/gen_michongs_schema.py --base E:/hu/Temp/michongs-sb/docs/schema.json --out flutter/assets/schema/sing-box.michongs.json --mirror app/src/main/assets/schema/sing-box.michongs.json --report flutter/assets/schema/sing-box.michongs.report.json` |

## 二、xhttp（手工补，生成器缺口）

来源 Go 类型：`option/v2rayxhttp.go`。在 `$defs/V2RayTransport.oneOf` 追加 `type = xhttp` 变体；新增 `$defs/XHTTPRange`、`V2RayXHTTPXmuxOptions`、`V2RayXHTTPOptions`、`V2RayXHTTPDownloadOptions`。

### 2.1 顶层字段（32，`V2RayXHTTPOptions`）

| # | 字段 | 类型 |
|---|---|---|
| 1 | host | string \| string[] |
| 2 | path | string |
| 3 | mode | enum: auto / packet-up / stream-up / stream-one |
| 4 | headers | HTTPHeader（string \| string[] 映射） |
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

`XHTTPRange`：接受整数 `1000` 或 `"100-1000"` 字符串（schema：anyOf integer / string pattern `^-?[0-9]+(-[0-9]+)?$`）。

### 2.2 xmux（`V2RayXHTTPXmuxOptions`，6 字段）

| 字段 | 类型 |
|---|---|
| max_concurrency | XHTTPRange |
| max_connections | XHTTPRange |
| c_max_reuse_times | XHTTPRange |
| h_max_request_times | XHTTPRange |
| h_max_reusable_secs | XHTTPRange |
| h_keep_alive_period | integer（秒） |

### 2.3 download_settings（`V2RayXHTTPDownloadOptions`，上下行分离，61 字段）

由 Go 嵌入结构展开：`enabled`(bool) + `ServerOptions`(server, server_port) + `tls`(→ OutboundTLSOptions) + `DialerOptions`(全部 dialer 字段) + `V2RayXHTTPOptions`(上面 32 个 XHTTP 字段)。

## 三、reality（生成器已输出，脚本断言）

| 定义 | 字段 |
|---|---|
| OutboundRealityOptions | key_share（enum hybrid/classical）、mldsa65_verify、version |
| InboundRealityOptions | mldsa65_seed、key_share（enum hybrid/classical）、fallback（→ InboundRealityFallbackOptions） |
| InboundRealityFallbackOptions | enabled、server、server_port、timeout、qos、max_conn |

## 四、vless encryption（生成器已输出，脚本断言）

| 变体 | 字段 |
|---|---|
| Outbound `type=vless` | encryption（string） |
| Inbound `type=vless` | decryption（string）、proxy_protocol（boolean）、proxy_protocol_accept_no_header（boolean） |

## 五、TLS（生成器已输出，脚本断言）

| 定义 | 字段 |
|---|---|
| OutboundTLSOptions | certificate_pin_sha256、certificate_server_name、phantom（→ OutboundPTLSOptions） |
| InboundTLSOptions | server_names（string \| string[]）、reject_unknown_sni（boolean）、phantom（→ InboundPTLSOptions） |
| OutboundPTLSOptions | enabled、password、handshake_timeout |
| InboundPTLSOptions | enabled、handshake_timeout、reject_unknown_sni 等 |

## 六、dialer 新字段（生成器已输出，脚本断言）

| 定义 | 字段 |
|---|---|
| DialerOptions | tcp_keep_alive_count（integer）、udp_gso（boolean）、resolve_on_detour（boolean）、tcp_concurrent（boolean） |

## 七、状态汇总

| 区块 | 来源 | 本次是否手补 |
|---|---|---|
| xhttp（32 + xmux 6 + download_settings） | Go 结构手写 | ✅ 手工注入 |
| reality（out/in/fallback） | 生成器输出 | 断言存在（本次未缺） |
| vless encryption/decryption/proxy_protocol | 生成器输出 | 断言存在（本次未缺） |
| TLS（out/in/PTLS） | 生成器输出 | 断言存在（本次未缺） |
| dialer 新字段 | 生成器输出 | 断言存在（本次未缺） |
| MiChongs 新增协议 anyx/quicx/nowhere/easytier/smart* 等 | 生成器输出 | 已在 base 中，无需补 |

## 八、验收与验证

- JSON 合法：`python -c "import json;json.load(open('flutter/assets/schema/sing-box.michongs.json',encoding='utf-8'))"`
- 结构断言：`V2RayTransport` 含 6 个变体（http/ws/quic/grpc/httpupgrade/**xhttp**）；`V2RayXHTTPOptions` 含 32 字段；`V2RayXHTTPXmuxOptions` 含 6 字段；`V2RayXHTTPDownloadOptions` 含 61 字段。
- 缺字段断言：OutboundRealityOptions / InboundRealityOptions / InboundRealityFallbackOptions / OutboundTLSOptions / InboundTLSOptions / DialerOptions 及 vless 变体的加密字段全部存在（脚本 `verify()` 内建，缺失即非零退出）。
- ext 未改动：`sing-box.json` sha256 前后一致。

> 关于“重生成”：已在本机用 MiChongs 分支（`go 1.25.5`，与本机 go.mod 一致）执行 `make schema` 的等价命令 `go run --tags "<DEFAULT_BUILD_TAGS_OTHERS>" ./cmd/sing-box schema` 重生成。首次因 `proxy.golang.org` 拉取 `sigs.k8s.io/yaml` 超时失败，改用 `GOPROXY=https://goproxy.cn,direct` 重试成功。新鲜生成物与仓库内 `docs/schema.json` **逐字节一致**（sha256 `2ae1c797…`，642,116 B，`$defs`=140），且同样**不含 xhttp**——既证明 base 未过期，也坐实 xhttp 是生成器的真实缺口。最终资产即以该新鲜生成物为 base 注入 xhttp 得到（与用 `docs/schema.json` 为 base 的输出完全相同）。