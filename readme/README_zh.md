# Flrone · 简体中文简介

> 完整英文版见仓库根目录 [README.md](../README.md)；英文精简版见 [README_en.md](README_en.md)。

## 项目定位

Flrone 是一款 Android 平台上的图形界面代理工具，基于 [sing-box](https://github.com/yuedaochangmendian/sing-box-ext) 内核（官方 alpha.16 + Throneproj 移动端补丁 + ext 特性）。它沿用 Throne 的引擎与数据模型，界面则整体替换为 Flutter 实现（改编自 FlClash 的 prism UI 层 / B-box 界面）。支持 Android 7.0（API 24）及以上，并支持 Android TV。本仓库以 GPL-3.0 许可发布。Xray 已不再支持：VLESS（含 XHTTP、mKCP、VLESS Encryption）全部走 sing-box。

## 与上游 Throne 的关系

本仓库是 [throneproj/ThroneForAndroid](https://github.com/throneproj/ThroneForAndroid) 的**下游发行版**：移动端桥接层按 `nb4a.properties` 中的 `THRONE_CORE_REF` 逐版本固定；sing-box 内核使用维护中的分支 [yuedaochangmendian/sing-box-ext](https://github.com/yuedaochangmendian/sing-box-ext)（官方 `v1.15.0-alpha.16` 基座 + Throneproj 移动端特性 + VLESS Encryption/XHTTP/mKCP/REALITY），按 `buildScript/apply-core-patch.sh` 里的 `v1.15.0-ext.12` 固定并由 CI 从源码构建。界面、桥接层与发布线由本仓库维护。上游自身的发行版、文档（throneproj.github.io）与捐赠渠道仍在上游仓库，本仓库不提供这些。

## 下载

请到 [GitHub Releases](https://github.com/yuedaochangmendian/flrone/releases) 下载。发布默认提供 **arm64-v8a** 单包（Android 7.0+ 的 64 位 ARM；`THRONE_ABIS` 可指定其它 ABI），并附带 `SHA256SUMS`；应用内更新会先校验文件大小与 SHA-256 再提示安装。每个正式版含 **两个版本**：**full**（全协议）与 **lite**（内核不含 WireGuard/AmneziaWG、OpenVPN/OpenConnect、NaïveProxy，界面隐藏对应出站，APK 约小 7 MiB）；`throne-update.json` 指向 full，故应用内更新始终升级到 full，lite 为手动下载。自 v2.0.0 起签名密钥与 1.x 不同，从旧版升级需先卸载再安装并重新导入订阅。

## 主要特性

1. **与 Throne 桌面端一致的数据模型**：分组与订阅（按组过滤、更新后测速、定时更新）、共享的路由配置、`.thrbackup` 备份格式（桌面端与移动端互通，可经 WebDAV 同步）。内置 1 个 Flrone 自编路由配置模板，首次安装时作为默认全局规则表；geosite/geoip 规则集目录在构建时按固定提交从 appshubcc/bett-rules 生成，模板只引用 bett-rules 标签；不再捆绑其他规则源。
2. **Flutter 单一界面**：内置 sing-box 仪表盘（实时流量、连接、日志）、批量测速面板、sing-box 感知的 JSON 编辑器，以及桌面小部件、快捷设置磁贴、Android TV 遥控器导航。
3. **单节点、订阅与工具箱**：手动导入的单节点有独立页面，选中项重启后保持；订阅名称可留空（服务端标题，其次 URL 主机），卡片显示剩余流量与到期时间（无到期显示「永久」）；Bettbox 风格网络工具箱。
4. **可校验的分发与自更新**：默认 arm64-v8a 单包、full/lite 两个版本、`SHA256SUMS` 与 `throne-update.json`（含签名证书 `signerSha256`）；该清单只由正式版（stable）发布流程生成，预览版不带。

## 反馈

请通过 [GitHub Issues](https://github.com/yuedaochangmendian/flrone/issues) 反馈问题与建议（提 bug 时请附上导出的日志并去除敏感信息）。涉及尚未公开的安全漏洞请按 [SECURITY.md](../SECURITY.md) 私下报告。贡献前请先阅读 [CONTRIBUTING.md](../CONTRIBUTING.md)。
