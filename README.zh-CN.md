# Flrone · 简体中文

[![CI](https://github.com/yuedaochangmendian/flrone/actions/workflows/ci.yml/badge.svg)](https://github.com/yuedaochangmendian/flrone/actions/workflows/ci.yml) [![Latest release](https://img.shields.io/github/v/release/yuedaochangmendian/flrone)](https://github.com/yuedaochangmendian/flrone/releases) [![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](LICENSE)

<p align="center">
  <a href="https://github.com/yuedaochangmendian/flrone/releases"><b>⬇️ 下载最新版</b></a> ·
  <a href="https://github.com/yuedaochangmendian/flrone/issues">问题反馈</a> ·
  <a href="docs/README.md">文档</a> ·
  <a href="README.md">English</a>
</p>

Flrone 是一款 Android 图形界面代理工具，内核为 [sing-box](https://github.com/yuedaochangmendian/sing-box-ext)（Throneproj 引擎 + 基于 FlClash prism UI 层重建的 Flutter 界面）。支持 Android 7.0（API 24）及以上，含 Android TV。

## 目录

- [本仓库定位](#本仓库定位)
- [安装与更新](#安装与更新)
- [主要特性](#主要特性)
- [支持的协议](#支持的协议)
- [订阅格式](#订阅格式)
- [开发](#开发)
- [反馈](#反馈)
- [致谢](#致谢)
- [常见问题（FAQ）](#常见问题faq)
- [文档索引](docs/README.md)

## 本仓库定位

本仓库是 [throneproj/ThroneForAndroid](https://github.com/throneproj/ThroneForAndroid) 的**下游发行版**：内核（sing-box、协议与配置面）按 `nb4a.properties` 的 `THRONE_CORE_REF` 逐版本固定并由 CI 构建；其上的界面、桥接层、发布线由本仓库维护。

- **单一界面**：自 3.0.0 起 Flutter UI 是应用唯一界面，旧 Fragment 界面全部退役（VPN 通知、分享/打开意图、快捷设置磁贴都落到其中）。
- **不再支持 Xray**：Xray 内核、Xray 形态的 VLESS 配置类型、Xray 多路复用设置、geo 数据与 XDRIVE 传输均已移除；VLESS（含 XHTTP、mKCP、VLESS Encryption）全部走 sing-box。
- **内核是维护中的分支**：sing-box 来自 [yuedaochangmendian/sing-box-ext](https://github.com/yuedaochangmendian/sing-box-ext) —— 官方 `v1.15.0-alpha.16` 基座 + Throneproj 移动端特性 + VLESS Encryption/XHTTP/mKCP/REALITY，由 `buildScript/apply-core-patch.sh` 的 `v1.15.0-ext.12` 固定并从源码构建。移动端桥接仍按每版 `THRONE_CORE_REF` 固定；上游内核发行支撑该分支。
- **两种内核 flavor（`THRONE_KERNEL`）**：默认 `ext` 为
  `yuedaochangmendian/sing-box-ext` `v1.15.0-ext.12`（见上）；设 `THRONE_KERNEL=michongs`
  则把 sing-box 切到可写分支 [yuedaochangmendian/sbextend](https://github.com/yuedaochangmendian/sbextend)
  `v1.15.0-alpha.16-michongs.4`——基于 throneproj `75157d58` alpha.16，加入 MiChongs
  REALITY / XHTTP / VLESS-encryption，并保留 juicity + v2raykcp。pin 位于
  `buildScript/apply-core-patch.sh`（`SINGBOX_FORK_REPO` / `SINGBOX_FORK_VERSION`），
  `utls` 取自 `MiChongs/utls`；默认仍为 `ext`。`michongs.4` 已在 fork 的默认/make 标签（`release/DEFAULT_BUILD_TAGS*`，`build_libbox` 使用）中启用 `with_xhttp`；但 Flrone 打包脚本 `buildScript/build-cshared.sh` 的 `FULL_TAGS`/`LITE_TAGS` 默认未含，需通过 `THRONE_TAGS` 显式带上 `with_xhttp` 才会编入 APK 内核。
- 上游自身的发行版、文档（[throneproj.github.io](https://throneproj.github.io)）与捐赠渠道仍在上游仓库。

### 安装与更新

- 发行默认提供 **arm64-v8a** 单包（Android 7.0+ 的 64 位 ARM）；`THRONE_ABIS` 可指定其它 ABI。请到 [GitHub Releases](https://github.com/yuedaochangmendian/flrone/releases) 下载；每个发行都带 `SHA256SUMS`，应用内更新会先校验大小与 SHA-256 再提示安装。
- **两个版本由维护者本地正式构建（`tools/local-build/local-stable.sh`）产出**；CI 的 `stable-release.yml` 只发布 **full**（lite 为本地附加资产）：

  | 版本 | 协议 | APK（arm64） | 应用内更新 |
  |---|---|---:|---|
  | **full** | 全协议 | ≈38.6 MiB | ✅ 更新目标（`throne-update.json`） |
  | **lite** | 不含 WireGuard/AmneziaWG、OpenVPN/OpenConnect、NaïveProxy（界面隐藏） | ≈31.5 MiB | ❌ 手动下载 |
- 自 v2.0.0 起使用与 1.x 冲突的签名密钥：从 1.x 升级需先卸载旧版再安装，并重新导入订阅。
- **预览版（`-pre.N`）是默认交付通道**：由维护者工作站用 `tools/local-build/local-release.sh` 构建并签名，作为 GitHub prerelease 上传；合并到 `main` 不会触发 CI 或构建。预览版 `versionCode` 低于同版本正式版（`X.Y.Z` 正式版为 `*999`，预览为 `*001..*998`），因此 Android 拒绝把预览装在正式版之上（`INSTALL_FAILED_VERSION_DOWNGRADE`）；从正式版回退到预览需先卸载。应用内更新只跟随 `releases/latest`，预览版不会触碰它——升级为正式版的路径见 `docs/release-runbook.md`。lite 版与所有预览均只在本地构建，GitHub Actions 不发布预览或 lite 版。

## 主要特性

- 与 Throne 桌面端一致的分组与订阅：按组订阅选项（过滤、清理、更新后测速）、前置/落地代理、HWID 请求头、带变更报告的定时更新
- **订阅会自我命名与描述**：名称可留空（服务端 `Profile-Title`，其次 URL 主机），每张卡片显示剩余配额与到期时间——未标注到期时显示 `Permanent`
- **手动导入的单节点**有独立页面，与配置卡分开；单节点导入进入该页，选中项在重启后保持
- **网络工具箱**：Bettbox 风格卡片网格，用于测速、流量统计、连通性、节点测试设置与出口检测
- 扩展内核上的 **REALITY**，包括面向早于 ML-KEM 的 uTLS 指纹的混合 X25519MLKEM768 密钥共享
- 关于页：点版本徽章检查更新，GPL-3.0 徽章打开许可页
- 桌面端 `.thrbackup` 格式备份，双向可恢复：保存、分享或经 WebDAV 同步
- 与桌面端共享的路由配置：内置 1 个 Flrone 自编模板，仅引用在固定提交上生成的 [bett-rules](https://github.com/appshubcc/bett-rules) 目录，并在全新安装时作为默认全局规则表；Android 专属规则条件支持应用、Wi-Fi 网络（SSID/BSSID）、网络类型与计费网络
- 自动选择（Auto Selector）配置：保持一个或多个分组内最优节点排名并自动切换
- Cloudflare WARP：内置的 WARP 路由模式
- URL、IP/国家与测速，含批量测试面板（实时进度、延迟直方图、最快服务器、排序/移除不可用/连接最快）
- 连通性测试：首页卡片与整页会经当前出口探测 Bettbox 服务清单（AI、流媒体、中国直连、社交、开发、游戏、加密货币），含延迟、状态分组与逐项重试
- 内置 sing-box 仪表盘（实时流量、连接、日志）
- 首页状态卡以区域指示符 emoji 徽章显示出口地区，地址旁显示位置与运营商，底部显示运行时长/位置/运营商；点击徽章重新检测出口 IP，服务停止时显示手机自身地址
- 日志页为 FlClash 原生日志视图：单一导出入口、空状态、命名当前记录的滚动条；列表在向下滚动后停止跟随最新行；每条记录分为「内容」与「来源」，过滤操作同时设置两条日志的录制级别
- sing-box 感知格式化的 JSON 编辑器
- 桌面小部件、快捷设置磁贴、从通知切换服务器
- Android TV：启动横幅、D-pad 导航、上一/下一服务器

## 支持的协议

| 类别 | 协议 |
|---|---|
| 主流代理 | SOCKS · HTTP(S) · Shadowsocks · VMess · VLESS · Trojan · AnyTLS · ShadowTLS · Snell · SSH |
| QUIC | Hysteria · Hysteria2 · TUIC · Juicity |
| VPN / 隧道 | WireGuard · AmneziaWG · OpenVPN / OpenConnect · MASQUE · NaïveProxy · Mieru · TrustTunnel |
| 自定义 | 自定义出站 · 自定义配置 · 出站链式代理 |

> **lite** 版省略 WireGuard/AmneziaWG、OpenVPN/OpenConnect 与 NaïveProxy；其余协议均可用。

## 订阅格式

支持多种格式，包括分享链接、多种 sing-box 配置的 JSON 表示、v2rayN 链接格式，以及对 Shadowsocks 与 Clash 格式的有限支持。订阅只会导入其中的出站（服务器），其路由规则会被忽略。

同时支持 Deeplink，详见[文档](https://throneproj.github.io/advanced/deeplinks/)。

## 开发

- **CI**（`ci.yml`，用于 PR 与正式版发布门禁）：Kotlin 单测 + debug 构建（c-shared `libthrone.so` 由 `buildScript/build-cshared.sh` 从固定上游 ref 构建，不走 gomobile/AAR）、Flutter 模块的 `analyze --fatal-infos` + 组件测试、[channel 契约审计](https://github.com/yuedaochangmendian/flrone/blob/main/tools/diagnostics/channel_audit.py)（桥接方法/事件失联即失败）、以及一项扫描，证明新构建的 Flutter AAR 只调用所固定 kotlin-stdlib/coroutines 提供的 API。合并到 `main` 不会触发 CI 或构建。
- **发布**：预览版在本地构建并上传（`tools/local-build/local-release.sh`，默认构建并上传；`--build-only` 仅保留本地产物）：tag `vX.Y.Z-pre.N`，说明取自 `CHANGELOG.md` 对应段落，无 `throne-update.json`，永不指向 `releases/latest`；`N` 自动递增，`VERSION_NAME` 仅在开辟新版本线时提升。正式版是维护者显式发起的晋升：官方路径为 `stable-release.yml`（GitHub 上唯一的发布路径，先以 `ci.yml` 对目标提交做门禁，再以 `channel=stable` 重建、打 `vX.Y.Z`、以 `prerelease=false` 与 `--latest` 发布并附带 `throne-update.json`，versionCode `*1000+999`）；维护者也可运行 `tools/local-build/local-stable.sh` 一次构建 full 与 lite 两个版本（arm64）并发布一个 `vX.Y.Z`（full 为更新清单目标，lite 为附加手动资产）。
- **规范**：`openspec/specs/` 存放治理规范，变更走 `openspec/changes/`。
- **设计文档**：[docs/roadmap.md](docs/roadmap.md)（路线）、[docs/bbox-bridge.md](docs/bbox-bridge.md)（桥接层）、[docs/bbox-flutter.md](docs/bbox-flutter.md)（Flutter 模块）、[docs/core-upgrade.md](docs/core-upgrade.md)（内核 pin 升级 runbook）、[docs/local-build.md](docs/local-build.md)（无 CI 的本地全量构建）、[docs/perf/perf-baseline.md](docs/perf/perf-baseline.md)（性能基线）、[docs/ui-consistency.md](docs/ui-consistency.md)（Prism 迁移的 UI 一致性契约）、[docs/device-checklist.md](docs/device-checklist.md)（发版前真机门禁）、[docs/prism-upstream.md](docs/prism-upstream.md)（vendored Prism UI 基线与漂移策略）。
- `Capabilities.kt` 是「哪些 B-box 专有特性存在」的唯一事实来源；桥接层为它服务的每个方法与事件都留有文档。
- **贡献**：开发环境、本地验证命令与分支/PR 流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 反馈

请通过 [GitHub Issues](https://github.com/yuedaochangmendian/flrone/issues) 报告 bug、请求特性或提问；issue 模板会要求导出日志与复现步骤。涉及不宜公开的安全漏洞，请按 [SECURITY.md](SECURITY.md) 私下报告。

## 致谢

- [yuedaochangmendian/sing-box-ext](https://github.com/yuedaochangmendian/sing-box-ext)：本应用的内核——Throneproj 的 sing-box 基座 + VLESS encryption、XHTTP、mKCP 与 REALITY
- [yuedaochangmendian/sbextend](https://github.com/yuedaochangmendian/sbextend)：可写的 `michongs` 内核分支——throneproj alpha.16 基座 + MiChongs REALITY / XHTTP / VLESS-encryption + juicity + v2raykcp
- [MiChongs/sing-box](https://github.com/MiChongs/sing-box)：移植的 REALITY / XHTTP / VLESS-encryption 特性来源
- [throneproj/sing-box](https://github.com/throneproj/sing-box)：[SagerNet/sing-box](https://github.com/SagerNet/sing-box) 的分支
- [throneproj/ThroneForAndroid](https://github.com/throneproj/ThroneForAndroid)：本项目沿用的引擎与数据模型

Android GUI：

- [MatsuriDayo/NekoBoxForAndroid](https://github.com/MatsuriDayo/NekoBoxForAndroid)
- [SagerNet/SagerNet](https://github.com/SagerNet/SagerNet)
- [shadowsocks/shadowsocks-android](https://github.com/shadowsocks/shadowsocks-android)
- [giturass/B-box](https://github.com/giturass/B-box)：本 UI 改编自其界面
- [chen08209/FlClash](https://github.com/chen08209/FlClash)：本界面所构建于其上的 Prism UI 层（`prism_ui`）
- [appshubcc/Bettbox](https://github.com/appshubcc/Bettbox)：本移植遵循的架构与数据面参考

## 常见问题（FAQ）

**与 Throne 或 NekoBox for Android 有何不同？**<br/>
它最初是 NekoBox for Android 的分支；v2.0.0 把内核与数据模型换成 Throne 桌面端的；本发行版随后又把 Throne 自带界面换成上文所述的 Flutter 界面——同一引擎、同样的配置类型、分享链接、路由配置与备份格式，一个现代化界面。

**可下载的路由配置/规则集从哪来？**<br/>
geosite/geoip 规则集目录在构建时按固定提交从 [bett-rules](https://github.com/appshubcc/bett-rules) 生成，是唯一捆绑的规则源。内置配置模板由 Flrone 自编，仅引用 bett-rules 标签；上游 Throne 的 `routeprofiles` 模板不再捆绑。你自行导入的配置仍可指向各自的 `.srs` URL。

**导入链接或订阅时为什么有些服务器被跳过？**<br/>
与桌面端一致，Extra Core、Chain 与 Auto Selector 配置不会从链接、订阅或共享路由配置导入，需在应用内创建；应用无法运行的节点也会被跳过，导入会报告被省略的项。
