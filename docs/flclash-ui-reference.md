# FlClash UI 参数实测参考

来源：`E:/hu/Temp/flclash/FlClash-main`（应用层）与 `chen08209/prism_ui`（设计系统，
经 GitHub API 取回，缓存于 `E:/hu/Temp/prism2`）。FlClash 的 `plugins/prism_ui` 是
未检出的 submodule，所以弹窗/形状/sheet 的实现不在应用树里——本文标注的 prism 行号
指取回的包源码。

## 1. 断点与视图模式

| 项 | 值 | 出处 |
| --- | --- | --- |
| mobile 上限 | 600 | `lib/common/constant.dart:141` |
| laptop 上限 | 840 | `lib/common/constant.dart:142` |
| 判定 | ≤600 mobile；≤840 laptop；否则 desktop | `lib/common/layout.dart:35-39` |
| 侧栏展开 | 仅 desktop | `layout.dart:43` |
| 文字缩放钳制 | 0.8 – 1.4 | `constant.dart:28-29` |

## 2. 列表边距（ListInsets）

按**列表所跨视图的宽度**取值，不是列表自身宽度。`prism metrics.dart:43-57`

| 档 | 宽度 | margin（左右） | leading（标题缩进） | trailing |
| --- | --- | --- | --- | --- |
| compact | < 400 | 16 | 16 | = margin |
| regular | 400 – 402 | 20 | 16 | = margin |
| wide | > 402 | 20 | 20 | = margin |

页面槽：`EdgeInsets.fromLTRB(margin, top, margin, bottom)`（`metrics.dart:63-64`）。

### 自适应缩放

```
scale = 1 + (textScale - 1) * 0.5      // metrics.dart:12-13
ap(n)  = n * scale                      // 可放大
mAp(n) = n * min(scale, 1)              // 只缩不放
```

边距类多用 `mAp`：字体放大时边距不会跟着膨胀。

## 3. 分节与行距

| 常量 | 值 | 出处 |
| --- | --- | --- |
| `listSectionGap` | 35.0 | `metrics.dart:74` |
| `listHeaderGap` | 6.0 | `metrics.dart:30` |
| `infoSectionSpacing` | 16.0 | `metrics.dart:20` |
| `infoSectionContentGap` | 8.0 | `metrics.dart:23` |
| `figureCardPadding` | H16 / V12 | `metrics.dart:27` |
| `baseInfoEdgeInsets` | all(16.mAp) | `metrics.dart:15-16` |

节头内边距：`LTRB(leading, 35, leading, 6) * 1.mAp`（`metrics.dart:76-80`）。

### 行高

| 项 | 值 |
| --- | --- |
| 最小行高（iOS 最小点击区） | 44.0 |
| 单行垂直内边距 | 15.5 |
| 双行垂直内边距 | 10.0 |
| 前置图标槽宽 | 24.0（中心距槽 12，标题距槽 40） |

`listRowExtent = max(44, titleH + subtitleH + 2 * padding)`（`metrics.dart:89-101`）。

## 4. 栏高与内容起点

| 常量 | 值 | 出处 |
| --- | --- | --- |
| `pageToolbarHeight` | 72.0 | `metrics.dart:113` |
| `sheetToolbarHeight` | 48.0 | `metrics.dart:114` |
| `sheetAppBarHeight` | 68.0 | `metrics.dart:115` |
| `appBarContentGap` | 12.0 | `metrics.dart:118` |
| `bannerBarClearance` | 59.0 | `metrics.dart:122` |
| `viewSwitcherHeight` | 44.0 | `metrics.dart:33` |

推导链（`prism context.dart`；第三行自 prism_ui `821e7a1eda` 起在 `list_sections.dart` 的 `_sectionsTop`）：

```
appBarInset       = FloatingBarScope ?? (紧凑sheet ? 68 : 系统top + 72)
contentTopPadding = TopInsetScope   ?? (紧凑sheet ? 68 : appBarInset + 12)
SectionsView 顶 padding = max(0, contentTopPadding - 节头padding.top)
bottomInset       = BottomInsetScope + 系统bottom
```

**页面的分组列表用 `SectionsView`**（`BoxPage` 默认即是）：列表减掉节头自带的 35，
首个带标题的节再把这 35 加回去；首个无标题的节由 `ListSectionGap` 留出同样的高度。于是无论
页面是否以标题开篇，首张卡片都落在 `contentTopPadding`。不能是 `SectionsView` 的手排弹层
用应用层的 `sectionsTopPaddingOf(context)`（`box_scaffold.dart`）取同一个值。

## 5. 卡片与栅格（应用层）

| 项 | 值 | 出处 |
| --- | --- | --- |
| 卡片间距 mobile / laptop / desktop | 8 / 12 / 16（× mAp） | `layout.dart:73-78` |
| 配置卡最小宽 | 300 | `layout.dart:80` |
| 配置列数 | `floor((w+spacing)/(300+spacing))`，钳 1–3 | `layout.dart:83-90` |
| 代理列数 | `max(ceil(w/250), 2)`，tight +1 / loose −1 | `layout.dart:64-71` |

## 6. 圆角体系

`prism shape.dart:4-18`。形状类型是 **RoundedSuperellipseBorder**（iOS 超椭圆/方形圆），
不是普通 `RoundedRectangleBorder`。

| 名 | 值 | 用途 |
| --- | --- | --- |
| none / xs / sm | 0 / 4 / 8 | |
| md / lg / xl / xxl | 16 / 20 / 24 / 28 | |
| `listGroup` | 26 | 内嵌分组列表的节 |
| `alert` | 34 | 弹窗（比 sheet 更圆） |
| `full` | 1000 | 胶囊 |

`AppCorner.fit(shortestSide)`：以 `shortestSide/3` 为上限逐级降档（`shape.dart:20-29`）。

## 7. 弹窗（AlertDialog / showFloatingDialog）

全部出自 `prism dialog.dart`。

### 尺寸

| 项 | 值 | 行 |
| --- | --- | --- |
| 弹窗宽 | 348 | 24 |
| 内容最大宽 | 300 | 25 |
| 最小宽 | 280 | 353 |
| 距窗口边距 | H40 / V24（再叠加键盘 viewInsets） | 352, 358 |
| 圆角 | 34 | 371 |
| 文字缩进 `_textInset` | 30 | 23 |
| 按钮缩进 `_actionInset` | 16 | 21 |
| 按钮高 | 48 | 22 |
| 按钮间距 | 8 | 20 |

### 内边距

```
标题：LTRB(30, 21, 30, 0)                                    // :426
正文：LTRB(contentInset, hasFields ? 16 : 6, contentInset, 20) // :438-443
      contentInset = hasFields ? 16 : 30                      // :412
按钮：LTRB(16, 0, 16, 16)                                     // :486-491
输入框：圆角 48/2 = 24；内容padding H(30-16-4)=10, V12         // :467-474
```

正文色：`onSurfaceVariant`，浅色 alpha **0.85**、深色 **1.0**（`:448-452`）。

### 遮罩

`alertScrim = 黑 alpha 0.2（浅色） / 0.48（深色）`（`color.dart:328-329`）。
sheet 的 `modalScrim` 与之相同（`:325`）。

### 动画

| 项 | 值 | 行 |
| --- | --- | --- |
| 总时长 | **404 ms** | 35 |
| 入场缩放 | **1.2 → 1.0** | 36 |
| 弹簧 | 临界阻尼，`withDurationAndBounce(duration: 275ms)` | 37-40 |
| 曲线 | `SpringCurve(spring, seconds: 0.404)` | 41 |
| 退场 | **仅淡出**，不缩放 | 33-34 注释 |
| 遮罩 | 与主体同一弹簧淡入淡出（非独立 barrierCurve） | 103 |

按压反馈：扩张 4、下拉 3、按下填充占比 0.4、深色默认键占比 0.5（`:28-31`）。

### 行为

弹窗开在**当前焦点所在的路由**上：从 sheet 内弹出时盖在该 sheet 之上，
而非跳到根导航（`dialog.dart:17-31`，`AlertHostRoute`）。

## 8. Sheet

`prism sheet.dart` / `snap_sheet.dart`。

| 项 | 值 | 出处 |
| --- | --- | --- |
| 圆角 | 38 | `sheet.dart:50` |
| 浮起内缩 | 8 | `sheet.dart:52` |
| 停靠位 | **[9/16 = 0.5625, 0.9]** | `snap_sheet.dart:26` |
| 转场时长 | **500 ms** | `snap_sheet.dart:188` |
| 弹簧刚度 | 1000/3（临界阻尼） | `snap_sheet.dart:30` |
| 堆叠时露出 | 10 | `sheet.dart:47` |
| 堆叠时缩放 | 0.9204 | `sheet.dart:48` |
| 堆叠遮罩占比 | 0.6 | `snap_sheet.dart:57` |
| 甩动阈值 | 0.8 / 满甩 0.3 / 最猛 0.75 | `snap_sheet.dart:35-37` |
| 释放投影 | `0.99/(1-0.99)/1000` ≈ 0.099 s | `snap_sheet.dart:40` |
| 橡皮筋 | 范围 100，系数 0.55 | `snap_sheet.dart:43-44` |
| 静止容差 | distance 0.5 / velocity 10 | `snap_sheet.dart:46` |
| 呈现容差 | distance 0.001 / velocity 0.02 | `snap_sheet.dart:51` |
| 键盘抬升解除浮起 | 120 | `snap_sheet.dart:60` |
| 滚轮同轮判定 | 500 ms | `snap_sheet.dart:55` |

## 9. 动效时长与曲线

### 设计系统基准

| 常量 | 值 | 出处 |
| --- | --- | --- |
| `midDuration` | 200 ms | `metrics.dart:124` |
| `commonDuration` | 300 ms | `metrics.dart:125` |
| `fadeTabDuration` | 220 ms | `motion.dart:7` |
| `fadeTabCurve` | `Curves.easeInOut` | `motion.dart:8` |
| `dropletSpring` | mass 1 / stiffness 165 / ratio 0.8 | `motion.dart:65-69` |

**减弱动效**：`context.motionDuration(d)` 在 `MediaQuery.disableAnimations` 为真时
返回 `Duration.zero`（`context.dart:48-49`）。这是统一开关，不是逐处判断。

### 应用层实际取值

| 场景 | 时长 / 曲线 | 出处 |
| --- | --- | --- |
| 代理卡片 | 300 ms · easeOutCubic | `views/proxies/common.dart:92-93` |
| 主题切换 | 200 ms · easeOutCubic | `views/theme.dart:943-944` |
| 调色板 | 250 ms · easeOutCubic | `widgets/palette.dart:89-90` |
| 当前出站 | easeOutBack（反向 easeInCubic） | `current_outbound.dart:730-731` |
| 分组标签 | easeOutCubic | `group_tabs.dart:106` |
| 标签页切换 | fade ? fadeTabCurve : easeOut | `pages/home.dart:330` |
| 搜索展开 | 多段 Interval（见下） | `ui/scaffold/scaffold_search.dart` |

搜索展开是**分阶段**的，不是一条曲线（`scaffold_search.dart:210-282`）：

```
slotCollapse : 0 → 1，区间 0.00–0.08，easeOut
glassLift    : 0 → 1，区间 0.02–0.12，easeOut
groupSwell   : 0 → 1，区间 0.27–0.36，easeOut
反向 slotCollapse : 1 → 0，区间 0.17–0.33，easeInOut
反向 glassLift    : 0 → 1，区间 0.06–0.16，easeOut
```

## 10. 分隔线与表面层级

分隔线（`prism divider.dart`）：占位高 **16**，线宽 **0**（hairline），
颜色 `onSurface` alpha **0.14**。

表面四级（`prism surface.dart:10-33`）：`page → card → block → inset`。
浮层取 `floatingOf`：**深色 block、浅色 card**——深色不逐级回退。

| 级 | 深色 | 浅色 |
| --- | --- | --- |
| page | surface | surfaceContainer |
| card | surfaceContainer | surfaceBright |
| block | surfaceContainerHigh | surfaceContainer |
| inset | surfaceContainerHighest | 同 |

## 11. 桌面窗口

| 项 | 值 | 出处 |
| --- | --- | --- |
| 标题栏高 | macOS 28 / 其它 32 | `layout.dart:10-13` |
| Win11 标题按钮 | 46 × 32 | `layout.dart:16, 22-23` |
| macOS 红绿灯区 | 78 × 32 | `layout.dart:47` |
| 置顶图标 | 16 | `layout.dart:20` |

## 与 Flrone 的对照要点

Flrone 的 `flutter/lib/ui` 是 prism 的 vendored 副本，`metrics.dart` 的
`listHeaderGap=6 / listSectionGap=35 / appBarContentGap=12 / pageToolbarHeight=72`
与本文一致。差异集中在应用层：FlClash 的卡片间距按视图模式 8/12/16，
配置栅格 300 最小宽、最多 3 列——这些是 FlClash 自己的布局策略，不属于 prism。
