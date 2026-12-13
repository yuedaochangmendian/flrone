# Flrone COUI 重写：共识与里程碑

日期：2026-12-12。分支：`coui`（从 main `03a899c2` 切出，永不合并）。版本线：**5.0.0**。

> **落地位置更正（2026-12-12）**：新应用工程为 **`E:\MyApplication`**（独立 Gradle 工程，AGP 9.4.0 /
> Gradle 9.6.0 / Kotlin 2.4.10 / Compose BOM 2026.02.01），不在 flrone 仓库内。
> 原因：M1 实测 COUI 2.1.0 传递依赖 `androidx.lifecycle 2.11.0`，其 AAR metadata 要求 **AGP ≥ 9.1.0**，
> 与 flrone 主线的 AGP 8.13.2 / Gradle 8.14.7 不兼容（`checkDebugAarMetadata` 失败）。
> flrone 的 `coui` 分支只保留本 spec 与分支约定，Go 内核与补丁链仍从 flrone 复用。

## 目标

把 Flutter UI 全量重写为 Kotlin/Compose + [COUI](https://github.com/suqi8/coui) 2.1.0（ColorOS 17 风格）。
观感验收基准：COUI 官方 example app。功能对等（37 页全部重写），不做渐进双栈。

## 已确认的决策

| 决策 | 结论 |
| --- | --- |
| 库 | COUI 2.1.0（Maven Central，Apache-2.0，`io.github.suqi8.coui.kmp:coui-*-android`） |
| 平台 | Android 单平台，minSdk **33**，compileSdk 37 / targetSdk 36 |
| 包名 | `com.throneflclash.coui`，显示名 Flrone COUI，与现有 Flrone 共存 |
| 签名 | 沿用 `throne-release` keystore（仓库外） |
| 数据 | **不兼容**旧 documents/ 与旧 THRN；全新 schema：**Room + DataStore** |
| 内核 | Go 内核与 `buildScript/core-patch` 补丁链原样复用；**薄 JNI + Flow** 重写封装；只做 **arm64-v8a** |
| 平台层 | 重写（Service/通知/磁贴/SAF/二维码/Wi-Fi/分应用代理） |
| 主题 | 收敛为 COUI 单一风格，删多主题/自定义主色 |
| flutter/ | 先断开 AAR 与入口，功能对等后删除 |
| 测试 | 数据/内核全覆盖等价测试 + Compose UI 测试基线 |
| 门禁 | 按新栈重建：退役 Dart 专属审计，保留 action_contract / config_golden / settings_contract |
| 观感验收 | 我跑模拟器自验（本分支允许），每页对照 COUI example |
| 内核升级 | 重写完成后单独一轮；上游 = MiChongs/sing-box releases |
| 版本/tag | 5.0.0-pre.N，沿用现有 tag 正则；全部 prerelease |

## 里程碑

- **M1 最小壳与构建链**：version catalog、Compose/COUI 依赖、新包名可安装最小壳（Scaffold + TopAppBar +
  PreferenceCategory + CardListGroup + SwitchPreference），模拟器截图对照 example，给出 AGP 8.13.2 /
  Kotlin 2.4.21 消费 COUI 2.1.0 的兼容性结论。
- **M2 内核 JNI**：薄 JNI + Flow 封装（启停、状态、action、hostCall），等价测试覆盖启停/reload 与配置 golden。
- **M3 数据层**：Room + DataStore，profiles/selection/settings 单写者重建；订阅队列串行/去重等价测试。
- **M4 壳与导航**：COUI Scaffold/导航 + 首页/代理两页。
- **M5 其余页面**：配置、节点、路由、日志、连接、测速、设置、外观（收敛）。
- **M6 高级功能**：JSON 编辑器（自绘高亮）、图表（Canvas）、二维码（ZXing/MLKit）、拖拽排序、备份、更新下载、分应用代理。
- **M7 门禁与发布**：新门禁、Compose UI 测试基线、5.0.0-pre.1。

## 进度（2026-12-13）

M1–M7 已完成，`v5.0.0-pre.1` 已发布；M6 高级功能余项 + VPN 平台层完成后发 `v5.0.0-pre.2`
（路由编辑/分应用/二维码/JSON 编辑/图表/拖拽排序/双语字符串/COUI 对话框规范，门禁 9/9）。
`v5.0.0-pre.3` 补 coui-nav 路由（NavDisplay + 可序列化路由键，预测式返回）。三版均为本仓库 prerelease，tag 指向 coui HEAD。
`v5.0.0-pre.4` 转为 FlClash 式布局（悬浮底栏/仪表盘/FAB/顶栏搜索，均 COUI 组件）、
APK 88→28.7 MB（jniLibs/dex 压缩 + 全量 R8）、补订阅管理与自动更新/连接列表/WebDAV/
更新检查/开机自启等（门禁 9/9）。
`v5.0.0-pre.5` 继续迁移前功能对齐：15 协议 typed 表单、节点 9 动作菜单与真实测速页、
配置 JSON 编辑/拖拽排序、预设/测试/订阅/路由/通知/内核设置页、连通性页、1x1 小部件、
通知动作、诊断包；修复 COUI 对话框需 root Scaffold popup host（节点菜单点不开）。
`v5.0.0-pre.6` 批量测速面板（整组测速/排序/移除不可用）与组合测试页（URL→服务→移除）。
`v5.0.0-pre.7` 导入识别重写（借鉴 throneproj/ThroneForAndroid 数据层）：QUrl 式切分、严格
Base64、vmess V2RayN/SIP002/reality/hysteria2/tuic 等参数、Clash YAML 最小解析、包装订阅
链接解包；16 个 JVM 单测。
工程实际落地：Kotlin 2.3.20 + KSP 2.3.15（KSP 无 2.4 构建）、AGP 9.4.0 / Gradle 9.6.0、
Room 2.8.5 + DataStore 1.2.0；instrumentation 门禁 6/6。
逐里程碑记录与踩坑见 `E:\MyApplication\docs\PROGRESS.md`。
余项：M6 高级功能剩余（JSON 编辑/图表/二维码/拖拽/分应用/路由编辑）、
coui-app 规范余项（双语字符串/coui-nav/overlays 对话框）、内核升级单独一轮。

## 已知风险

- COUI 基线是 Kotlin 2.4.10 / CMP 1.11.1 / AGP 9.3.1；本工程 AGP 8.13.2 / Kotlin 2.4.21 / Gradle 8.14.7。
  M1 实测消费兼容性；冲突时优先降 COUI 侧诉求（Gradle 9 有失败记录，不升级）。
- COUI 无 JSON 高亮编辑器、图表、二维码解码、拖拽排序组件，需自绘或引入成熟库。
- 37 页功能对等的工作量以月计；每个里程碑可独立构建、可安装、可回退。
