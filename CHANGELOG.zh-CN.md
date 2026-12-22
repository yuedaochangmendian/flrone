#### 4.20.0

这一线加固了内核切换暴露出来的几个面：全新安装能再次导入单节点，配置构建器不再输出
内核会拒绝的字段，CI 也不再对从未真正跑过的检查报绿。

**变更**

* **内置 Yixuan `reF1nd` 路由与 DNS 预置。** 路由预置新增 `Yixuan reF1nd`
  （YouTube QUIC 拒绝、广告域名拒绝、AI/Telegram/境外规则集走 `proxy`、私有与
  国内目标直连），与 `Split CN Direct` 并存；两者改为 `{name, rules}` 对象格式，
  预设选择器可直接读取。DNS 页新增配套的结构化 DNS 预置（Google DoH 经代理、
  阿里 DoH 直连、FakeDNS 禁用 IPv6、hosts 引导、final direct、缓存 4096 条持久化、
  超时 2s），DNS 服务器建议列表同步加入这些端点。与默认路由一致，不包含
  `clash_mode` 与可能因解析失败中断连接的 `resolve` 规则。
* **全新安装不再让单节点导入失败。** `profiles.json` 在首次写入前并不存在，而创建路径
  严格读取它，于是本该播种这份文档的那次导入得到「profiles.json is missing (migration
  has not run)」。现在创建路径上容忍「确实不存在」——当前分组的查找、`config.prepare`
  的 profile 解析、首次插入所需的成员查找——而损坏的文档仍然抛错。`GroupRepo` 的纯读
  取保持严格：绝不回退到已退役的 Room 行。
* **导入的单节点落在用户看得见的地方。** 节点进的是单节点容器，而订阅网格从不列出它，
  此前有四条导入路径停在不显示它的界面上：粘贴的单节点、粘贴的批量、添加页的文件/
  剪贴板/二维码导入，以及平台意图（分享链接或系统交给应用的文件）。四条现在都会切到
  节点页。
* **配置构建器不再输出内核会拒绝的字段。** 内核解码是严格的，一个未知键就会拒绝整份
  配置。已修：TLS 的 `fragment` 与 `record_fragment` 在内核里互斥却同时输出；路由动作的
  `tls_fragment` / `tls_record_fragment` 同理；xhttp 不再带已移除的
  `congestion_controller` / `cwnd`，并补上内核的 `quic_congestion` / `quic_up` /
  `server_max_header_bytes` / `user_agent` / `download_settings`；空的 NTP `interval`
  不再输出（否则时长解析失败）；规则的编辑器 `name`——路由页把它当标签保留——在到达
  内核前被剥掉，内核没有这个字段。
* **不再提供 mKCP。** 内核没有这个传输，用它的 profile 永远起不来。现在构建会点名报错，
  而不是生成一份内核拒绝的配置；编辑器也不再提供它，存量 profile 仍显示其字段以便
  改掉传输类型。
* **TLS `spoof` / `spoof_method` 真正生效。** 两者此前被解析后从不写出，带它们的
  profile（juicity 导入器会存这两个）就静默地不带 TLS 伪装运行。
* **状态卡片改用共享骨架。** `DashboardCard`、`DashboardCardHeader`、
  `DashboardCappedRow`、`DashboardFitText`、`DashboardDensity` 与 `StatusCardMetrics`
  取代了卡片自带的头部行、阴影列表和散落的硬编码。
* **CI 构建预览版实际交付的内核。** 此前没有任何 workflow 设置 `THRONE_FLAVOR`，CI 只
  构建 full 而预览版带的是 lite；现在 lite 与 full 一同构建并校验。schema 门禁原本拿
  原始 `cmd/schemagen` 输出去比提交的后处理资产——这一对永远不可能相同——已改为校验
  编辑器真正依赖的不变式。golden 配置测试不再静默跳过内核校验：不带 build tag 运行时
  37 个夹具里有 30 个从未被检查过，现在这个缺口会被报告出来。
* **四处运行时修复。** 接口监视器启动失败时既不释放 handle 也不清 map 项；`stopTun`
  可能在拨号 goroutine 仍通过它调用 `protect` 时删掉 tun 的 JNI 全局引用；已销毁引擎
  排队的 `core.nativeClose` 可能关掉新引擎刚接管的内核；五处 `restore` / `set` 把缺键
  当成「清空」并返回成功，其中 `settings.documents.restore` 会删掉两个实时文档。
* **代理与配置页支持 FlClash 风格的下拉刷新。** 代理页手机上在网格顶部下拉可测试当前
  分组延迟（闪电图标、过阈值震动）；配置页下拉重新更新全部订阅，桌面端配置页顶栏提供
  同样的同步按钮；选择器模式下不启用下拉与回弹。
* **默认域名解析改用远程 DNS。** 默认路由与由预设创建的 routing 表都从 `dns-direct`
  改为 `dns-remote`；未指定解析器的路由文档也会回退到它，并沿用设置中的出站域名策略。
* **访问控制移除全选并让列表避开底栏。** 分应用代理页的全选按钮已删除，应用列表底部
  为最后一项留出空白以避开悬浮底栏；被抬升的顶栏项打开的溢出菜单锚定到顶栏右端，不再
  从左上角展开。
* **状态卡片地区行仅显示城市**，国家仍由旁边的圆形国旗徽章呈现。
* **网络切换后 VPN 的底层网络保持同步。** 默认网络监听此前只把新网络记给内核，从未
  通知运行中的 `VpnService`，其 `setUnderlyingNetworks` 仍指向建立隧道时的旧网络——
  系统因此撤掉 VPN 网络的 `INTERNET` 能力，部分依赖网络能力判断的应用在切换后一直
  显示「等待网络连接」。现在每次回调都会同步 VPN 的底层网络（丢失时为 `null`，跟随
  系统默认网络；新网络到达时更新为新网络）。
* **每个页面独立成文件。** 最后四个多页面聚合库（`appearance.dart`、
  `configurations.dart`、`settings.dart`、`settings_pages.dart`）拆分为各自的
  `*_page.dart` 文件及共享的非页面表单/操作辅助文件；`naming_audit.py` 的页面后缀
  异常归零。
* **桥接与设置管线按域拆分。** `FlronePlatformBridge` 将设置、备份/文档、平台/实时
  处理分别委托给 `FlroneBridge*Handlers.kt`；Go 设置默认表由
  `tools/gen_settings_defaults.py` 从 `SettingsRegistry.kt` 生成（共享行自动生成，
  Android-only 行保留手写）；CI 新增 `prism_diff.py --strict` 门禁拦截未记录的
  Prism 漂移。

**从 v4.19.0 或更早升级**

* **v1 路由文档不再让配置构建失败。** 路由文档在 2026-12-08（v4.19.0 发布之后）变成
  版本 2 的多路由表库，而读取端拒绝任何版本号不是 2 的文件——于是升级后整个构建失败、
  隧道起不来。现在 v1 文档被读作单 profile 库（id 1，名为 Default），并在启动时重写为
  v2；revision 保留，比本构建更新的版本仍然拒绝。

**路由**

* **备份重新带上全部路由表。** Dart 路由文档层还在读已退役的 v1 形状，所以每次导出都
  丢掉用户的路由表，而容器仍声称带有路由、恢复时静默跳过。现在导出带上整个 v2 库，
  容器只在确实有路由行时才声称带路由；挂载总线的恢复替换整个库（内核同时接受
  `{"profiles": [...]}` 与旧的 `{"route": ...}`）；配置卡片的规则数读活跃表。
* **默认路由不再因 DNS 失败而断开连接。** 裸的 `{"action":"resolve"}` 规则已删除：内核
  让失败的解析成为致命错误且没有容错 resolve（`match_only` 只改变成功结果的用途），
  而指定 `server` 仍然致命，且在 `use_dns_object` 下会因构建器的 DNS tag 都不存在而
  破坏配置。`geoip-cn` 仍匹配 IP 目的；仅靠 `geoip-cn` 匹配的域名现在落到
  `final: proxy`。内置 `Split_CN_Direct` 预设同样删掉了这条规则。
* **默认路由的 QUIC 拒绝现在真的是 QUIC。** 此前它拒绝所有 UDP/443 包，包括后面规则
  会直连的私有地址与国内地址的 HTTP/3；现在带 `protocol: quic`。
* **默认路由的死 AI 规则已删除**，连同只有它引用的规则集——它把 AI 域名路由到
  `proxy`，而 `final` 本来就是 `proxy`。
* **给规则起名不再让每次构建失败**——编辑器的 `name` 标签会到达内核，而内核没有这个字段。
* **镜像与出站域名策略作用到默认路由。** `rulesetMirror` 此前只改写 adblock 与前置
  规则集的 URL，默认路由仍直连 `raw.githubusercontent.com`；现在每个 remote provider
  都走镜像。默认解析器丢掉了设置提供的 strategy，所以「出站域名策略」对它无效；构建
  会补上这个空缺，文档自己写了 strategy 时仍以文档为准。`rulesetMirror` 的默认值也改为
  0（GitHub 本身）——这才是它自己注释所说的，而此前的默认值正是注释警告会超时的那个
  镜像——选择器的名称现在与构建器实际使用的镜像一致。
* **选择规则的 IP 版本不再让保存失败。** 编辑器把 `ip_version` 存成字符串 "4"/"6"，
  而内核声明的是 int。

**宿主桥接**

* **又有十个通道方法对畸形载荷大声失败**，不再把缺键当成真实值：`markers.restore`
  （`rows: null` 会清空所有 markers）、`backup.container writeBytes`（缺 `bytes` 会把
  容器截成 0 字节）、`settings.set`（缺 `value` 会静默翻转安全开关）、
  `dashboard.lan.set`、`systemProxy.set`、`wifi.watch`、`subscription.foreground`、
  `driver.ready` 与四个 `*.visible` feed。
* **超时的文档写入不再看起来像成功。** `addProfiles` / `addGroups` 把 60 秒超时当作普通
  取消捕获并正常返回，调用方拿着临时负 id 继续，而写入仍可能落盘；重试会重复插入。
* **失败的启动不再拆掉下一次启动。** `start()` 自身失败时不推进 generation 计数器，
  于是重试拿到了陈旧 tun token 仍携带的同一个编号。
* **旧引擎不再清掉新引擎的 FFI 声明**——该清除现在与旁边的 hooks 一样做身份校验。
* **内核不再删除其他写入者的临时文件。** 它的启动清理接受任何以 `.tmp` 结尾且含
  `.json.` 的文件，这同样匹配 Kotlin 的 `settings.json.<nano>-0.tmp` 与 Dart 的
  `profiles.json.<micros>.tmp`；现在只删自己的 `route_object.json.*.tmp`。
* **网络切换现在在「新网络到达」时重置，而不是在「旧网络丢失」时。** Android 把
  Wi-Fi ↔ 蜂窝切换报成两次回调：先丢失旧网络，再到达新网络。重置规则两条都应答，
  于是「丢失」那一次把时间守卫唯一的应答名额花在了一个没有网络可重建的时刻，而紧随
  其后的「到达」被当作已应答而拒绝——整个切换过程一次有效重置都没有，旧连接一直挂着。
  现在「丢失」只被记住而不应答，其后的「到达」才是真正的切换点。
* **唤醒重置不再抢在自己的唤醒前面。** 亮屏接收器把 doze 提示和连接重置作为两次派发
  发出，各起一个线程，谁先到内核没有保证。而每个 group outbound 的 `InterfaceUpdated`
  在内核处于 device-paused 时直接返回，于是先到的重置关掉了连接却什么都没刷新——
  隧道带着重置本该清掉的陈旧接口与 resolver 状态起来。现在两者作为一个有序整体过桥，
  提示在前。
* **两条重置路径都会记录自己的判定。** 此前一条日志都不写，重置「没发出」和「被拒」
  无法区分。被拒的网络变化现在会打印守卫读到的各个时间戳。

**设置与界面**

* **「恢复默认」覆盖它显示的每一行。** TUN 页漏了两个 TUN 地址行，Core 漏了日志级别，
  Presets 漏了三个 TLS spoof 行却仍带着内核已不再有的那一行的键。测试现在钉住全部
  九个列表的行↔键对应。
* **切换配置不再落到错误节点。** 优先成员取自当前选中的组而非正在切过去的组，
  于是回退会静默选中该组的第一个成员。
* **重连后能力集刷新**——清单对象此前按身份比较，能力变化从不重建导航。
* **状态卡片加入 FlClash 的 bloom 风格。** `GlowBackdrop` 与 `BloomStartToggle` 与
  classic 的 cookie 背景和 `StartToggle` 并存，且默认 `bloom`，与上游一致。仅外观与
  动效：不新增偏好项、不新增设置入口、不改变行为。
* **页面的顶栏按钮不再比页面活得久。** 卡片路由会把页面的顶栏按钮提升到根 overlay，
  好让它们在页面移动时保持不动。2026-12-20 的 Prism 同步丢掉了那道绘制期闸门——它
  原本阻止被提升的副本在其页面不再是当前页之后继续绘制——于是当初报的症状随之回归：
  上一个页面的按钮出现在每一个工具页上。`bar_item_presence.dart` 重新在绘制期设闸
  （页签停用或路由不再是当前页就什么都不画；源盒无法定位时也什么都不画，而不是沿用
  上一次的位置）；`PrismApp` 装回路由观察者，使对话框在不动路由的情况下改变的闸门
  也能重绘；从被提升的按钮打开的弹窗不再解析锚点，因为那份副本是按 overlay 原点布局
  的。这是同步的补丁表里唯一被误记为「已由上游接管」的 kit 文件。
* **状态卡片的地区徽章换成 FlClash 的圆形国旗。** 原先的四叶草徽章里放 Twemoji 国旗、
  查询时转圈，现在是 `circle_flags` 的圆形 SVG；出口国家变化时经
  `shaders/flag_globe.frag` 像地球一样翻转，而不是直接换图。重试、等待态骨架屏、
  未知国家占位都没变；宿主给出全名而非国家代码时仍显示文字，因为没有对应的国旗。

**文档**

* 修正了 17 处与代码矛盾的陈述：默认规则列表与文档名、版本号与测试数、CI/本机 JDK
  钉版、ADR 索引、所有权清单（`host_facts.json`、`boot_guard.json`，以及 `route_object.json`
  的 Dart 离线回退写入者）、原子写协议的文档/锁名称与锁覆盖范围、README 署名与设备清单
  里的 mKCP、路由规范。

**已知缺口**

* Dart 写入器会 flush `profiles.json` 的字节，但无法在 rename 之后 fsync 目录：
  `dart:io` 的 `Directory` 不暴露可 fsync 的句柄。在这个窗口里断电可能留下旧文件名或
  零长度文件。补上它需要平台通道。

#### 4.19.0

这一线重构了节点编辑器，并统一了发布形态。

**内核换成已发布的 MiChongs sing-box（preview 65）**

* **内核是 `MiChongs/sing-box v1.15.0-beta.3-xiaobaf14g.1`，按上游原样使用。** 它取代了已不存在
  的 `yuedaochangmendian/sbextend` 分支；内核不做任何补丁。基底为 SagerNet 1.15.0-beta.3
  加 MiChongs REALITY / XHTTP / VLESS-encryption。
* **自动选择器已移除。** 内核没有 `auto-selector` 出站类型，应用侧整体移除：编辑器、运行时
  状态与 pin 操作、配置构建器的规划器以及 Go 动作处理器。存量该类型配置在构建时会报通用的
  「类型不支持」错误，其他配置不受影响。
* **`setScreenOff` 随之移除。** 它只负责在应用退到后台时让内核的自动选择器少探测，新内核没有
  这个钩子。设备 doze（`setDoze`）不变。
* **JSON 编辑器的 schema 已按新内核重新生成。** 不再提供 `auto-selector`；`ccm`/`ocm` 服务随
  内核一并移除；IKEv2/SSTP 端点只出现在编辑器 schema 中（应用内核不带这两个构建标签，启动时
  会拒绝）。
* **VPN 登录改走内核的统一 VPN 接口。** OpenVPN 与 OpenConnect 的认证质询来自
  `adapter.VPNEndpoint`；应用侧对话框不变。
* **不再随仓库分发任何模块源码。** 内核 `go.mod` 替换的模块全部是已发布的 Go 模块，
  `utls` 与 `localmods` 源码副本已删除（约 21 MB）。

**UI 同步 FlClash v0.9.7-pre.2（preview 65）**

* **Prism UI 整体替换为 `821e7a1eda`**（FlClash v0.9.7-pre.2 所钉的提交，`753da5f8` 之后
  25 个提交），不再保留任何本地补丁：kit 文件即上游字节。页面用 Prism 的 `SectionsView`
  排布分组，首张卡片无论页面是否以标题开篇都落在栏下同一高度；表单错误改为 FlClash 的
  横幅块，显示在行之上。
* **栏与横幅按 Prism 的规则。** 栏上前两个按钮共用一个胶囊组，表单的确认按钮也在其中
  （此前在本项目里是独立按钮）。通知横幅显示期间会挡住其下方的按压（此前可穿透），且
  不再被读屏播报。开关行的开关是独立的语义节点，自身不带名称（此前与行标题合并）。
* **主色墨色改随上游的色调阈值**，不再按本项目测量对比度选取：默认橙色在鲜明/淡染色
  风格下，实心主色表面上的文字对比度为浅色 3.6:1、深色 3.3:1。
* **依赖。** 移除 `super_sliver_list` 与 `freezed_annotation`（日志列表改用 Prism 的
  `PrismListView`；Freezed 已随上游模型移除）；图形取自 kit 内置副本，`material_new_shapes`
  仅作为对照 oracle 的 dev 依赖保留。

**UI 同步 FlClash v0.9.6（preview 53）**

* **Prism UI 同步到 `753da5f8`。** 分段控件换成 iOS 27 的弹簧滑块（支持按压拖动，新增
  按尺寸变体）；配色加入实心状态填充色；页面过渡、侧滑返回与弹层在被覆盖页面移动时
  开销更小；scaffold、玻璃捕获与文本做了绘制/布局优化。
* **首页。** 新增第二张状态卡「会话」，显示运行时长与出站模式；出口 IP 质量加入
  FlClash 的纯净度评分（0–100，优/普通/风险三档），显示在质量标签旁与详情中。
* **新默认主色。** 新安装与「重置主题色」改用 FlClash 的橙红 `#F04D13`，并置于
  主题色列表首位。
* **路由。** 路由编辑页不再列出规则集（规则逐条从配置目录中选择）；规则集/嗅探器
  选择器改为弹层，以弹层弹簧从规则表单上浮，而不再打开整页表单。

**修复与后台保活（preview 52）**

* **后台保活，移植 Bettbox 的做法。** 通知页新增「高优先级通知」：服务通知切到静音的
  `IMPORTANCE_HIGH` 渠道（`service-vpn-high` / `service-proxy-high`），运行中切换即时
  重新提权；服务通知改为常驻（ongoing），并在亮屏/解锁时重新 `startForeground`
  （部分厂商 ROM 需要这一次重申才认前台服务）。VPN 服务声明 `SUPPORTS_ALWAYS_ON`，
  系统「设置 → VPN → 始终开启」现在能选到 Flrone。
* **「后台限制」入口可用。** 原先点它调的是国内应用分类器；现在按厂商打开自启动页
  （MIUI/HyperOS、EMUI/HarmonyOS、ColorOS、OriginOS、Flyme、ZUI），找不到则回落应用详情页。
  电池优化行在系统判为「受限」时如实显示，不再误报允许后台运行。
* **三处假入口。** 配置编辑器的「模板」仅在空文档时可用（原先在已填充文档上静默无反应）；
  「校验」成功提示现在会出现（host 成功时无返回，旧的判空让提示永远不可达）；
  关于页删除「评价应用」——应用没有 Play 上架（实测 404）。
* **局域网监听表单校验 revision。** `dashboard.lan.set` 之前忽略 revision，陈旧表单会覆盖
  新改动；现在 revision 不匹配会被拒绝。文案也不再声称监听器属于「当前配置」——混合入站
  为所有配置共用。
* **清理空转调用。** 删除 `subscription.schedule` 兼容空桩（URL 编辑后的刷新入队本就在
  Dart 订阅队列）；`clear_dns_cache` 空钩子补注释说明是有意为之。
* **「重置设置」行与邻居一致。** 「其他」分组里的重置行改为与「日志」「关于」同款图标
  配色、按压反馈和尾部箭头。

**变更**

* **参考式节点编辑界面。** 每个参数行改为「前置图标 + 参数名 + 值堆叠在下」，点整行编辑
  （文本/端口/密码弹框、选项弹层或开关切换），取代原先「标题左、输入框右对齐」的行内编辑；
  服务器与端口恢复为两行，多路复用独立可折叠分组，首个分组标题为「Protocol」。
* **arm64-v8a、full 与 lite。** 发布默认 64 位 ARM；每个正式版含 full 与 lite（lite 去掉
  WireGuard/OpenVPN/OpenConnect/naive）；状态卡显示最先可达的出口结果。
* **内核 flavor（`THRONE_KERNEL`）。** 默认 `ext` 内核仍为
  `yuedaochangmendian/sing-box-ext` `v1.15.0-ext.12`；设 `THRONE_KERNEL=michongs` 则把
  sing-box 切到可写分支 [yuedaochangmendian/sbextend](https://github.com/yuedaochangmendian/sbextend)
  `v1.15.0-alpha.16-michongs.4`——基于 throneproj `75157d58` alpha.16，加入 MiChongs
  REALITY / XHTTP / VLESS-encryption，并保留 juicity + v2raykcp。pin 位于
  `buildScript/apply-core-patch.sh`（`SINGBOX_FORK_REPO` / `SINGBOX_FORK_VERSION`），
  `utls` 取自 `MiChongs/utls`；默认仍为 `ext`。`michongs.4` 已在 fork 的默认/make 标签（`release/DEFAULT_BUILD_TAGS*`、`build_libbox`）中启用 `with_xhttp`，且 `buildScript/build-cshared.sh` 对 `michongs` 预设自动追加 `with_xhttp`，常规构建即含 XHTTP；显式 `THRONE_TAGS` 仍可覆盖。
* **更健壮的配置导入。** 整份 sing-box 配置按 `outbounds` 导入（忽略 dns/route/inbounds）；未知字段与未知出站类型保留而非整份丢弃；识别 SIP008 `id`/`remarks` 与 `{nodes:[...]}`/clash `proxies` 形状；编辑 schema 接受内核已知但 schema 未建模的字段。
#### 4.18.0

这一线加入配置合并、应用内更新安装闭环，并把过去要靠 adb 取的诊断信息做成一键导出。

**变更**

**正式版 4.18.0**

* **两个版本。** 4.18.0 是 4.18.0 线的首个正式版，基于同一应用构建两个签名包：
  **full**（全协议）与 **lite**（内核不含 WireGuard、OpenVPN、OpenConnect、naive，
  对应出站类型在界面隐藏），arm64 APK 从 38.6 MiB 降到 31.5 MiB；两者均为 arm64-v8a。
* **IP 卡片显示最先可达的结果。** 出口探测并行竞速、谁先返回有效结果就显示谁
  （并新增 HTTPS 兜底），且给可达但较慢的节点更长时间，不再因某个来源错过短窗口
  而误判不可达。

**修复（preview 22）**

* **IP 卡片先显示可达结果。** 出口探测改为所有来源并行竞速，谁先返回有效结果就先用谁，
  不再死等首选来源的 700ms 窗口；新增 HTTPS 源 `https://api.ip.sb/geoip`，避免
  ip-api 明文等来源被网络环境阻断时，明明可联通却显示“不可达”。位置与质量信息随后
  补齐。

**加固（preview 18）**

* **备份恢复流式化。** WebDAV 与本地 SAF/分享导入改为经有上限的私有文件流式
  处理，不再持有 base64 副本；恢复接收 `thrPath` 并在成功/失败后删除暂存文件，
  峰值从数百 MiB 降到数 MiB。
* **路由文档锁。** 内核与 Dart 使用同一把
  `documents/global_route_rules.json.lock` 包住每次读-合并-写，关闭 §5.2 的
  最后一个写者窗口。
* **清理与 i18n。** 删除最后的 host_call 死分支与过期 Kotlin/Go 注释，移除每个
  locale 的 17 条未用资源，VPN consent 通知补齐 19 种语言，Flutter 测试启用
  `unawaited_futures`。

**加固（preview 17）**

* **内核生命周期与 action bus。** 代际 token 拦住过期的 core/TUN 收尾，JNI
  跨线不再阻塞主线程，message port detach 纳入 C ABI（35 个 live
  exports），Go action bus 增加有界 deadline、encoded-result 回退与 panic
  围栏。
* **配置与订阅。** 多 selector 状态不再复用主 plan，选择写入无竞态
  （rename-take 锁），订阅刷新有整体 deadline、重试/guard 上报与 apply 终态
  校验。
* **数据与备份。** 文档写入改为原子（fsync/rename），恢复 journal 按 phase
  自愈且未治愈回滚时拒绝新恢复，备份上限与键过滤两端一致。
* **安全。** Android 与 Dart 明文策略对齐（仅 loopback/私网字面量），WebDAV
  增加显式本地网明文 opt-in，导入的 remote URL 保存前即拒绝，宿主错误脱敏。
* **UI 与无障碍。** 48 dp 点击目标、图表语义、reduce-motion 覆盖、恢复的
  i18n 门禁，以及明确的 WebDAV/恢复对话框。
* **后台开销。** 仪表盘 cadence 自适应（可见 1 s、隐藏 5 s；低内存设备
  2 s/10 s），小组件与通知在息屏时节流，Dart 隐藏时暂停 sparkline/通知。
* **清理与门禁。** Kotlin、Dart、Go、C/C++ 与工具链的死代码清理；bindgen
  逐字节输出 action-bus 与 FFI 形状；本机通过 1649 个 Flutter 测试、827 个
  JVM 测试与三 ABI 构建。

* **合并配置。** 选择两个或更多配置卡：内核合并它们保存的 sing-box 文档
  （出站、路由规则与规则集；tag 冲突会重命名并同步改写引用），结果经 Dart
  文档服务创建为一个新配置。原配置保持不变，弹窗会列出全部提示（重命名的
  tag、只保留首份的段、冲突的规则集 tag）。
* **应用内更新安装。** 带更新清单的版本会在应用内下载当前 ABI 的 APK，流式
  校验 SHA-256 后交给系统安装器；宿主会再次校验大小、摘要、包名、版本、
  签名与签名指纹才提交 PackageInstaller 会话。没有清单的旧版本仍走浏览器
  下载。
* **更新下载断点续传。** 传输中断会留下 `.part` 文件与一份小 sidecar（URL、
  摘要、大小、ETag），下次尝试在服务器仍是同一版本时用 `Range`/`If-Range`
  从断点继续；资源已变、Content-Range 不匹配或返回 416 则干净地从头重来。
  续传对可保留一周（更旧的残留会被清理），显式取消与大小/校验拒绝仍会删除；
  续传前会先分块重算已有字节的哈希，最终 SHA-256 与大小门禁不变。
* **内核升级到 sing-box alpha.16。** Throne pin 升到 `8cf3333e`（1.5.0 dev），
  自维护 fork 重基为 `v1.15.0-ext.12`，基底为官方 `v1.15.0-alpha.16`。自旧基座
  以来的 135 个内核提交带来 OpenConnect/Cloudflared/AnyTLS/ShadowTLS/Snell/
  VMess 修复、新的 QUIC/H2/H3 包路径、FakeIP 持久化以及 Android
  auto-redirect/TUN/DNS 修复；XHTTP、mKCP、VLESS Encryption 与 Juicity 全部保留。
  桥接 overlay 只需两处适配（上游的 probe 超时辅助函数与 scan 请求的
  `TraceColo` 字段），schema 已随新内核重新生成。
* **清除 B-box 时代标识。** UI 偏好文件改为 `flrone_ui`（首次读取时复制
  `bbox_ui` 并删除旧文件），出口模式键改为 `flrone_outbound_mode`（旧
  `bbox_outbound_mode` 行在读取和每次设置写入时迁移，备份恢复同样生效）；
  残留的线程名、临时文件前缀、日志前缀、测试数据和旧 Bbox class 一并改名或
  删除。迁移不会丢失用户数据或设置。
* **IP 卡片更快出结果。** 出口探测不再等 450ms 的启动形变结束，而是在形变期间
  就开始（旗帜旋转仍暂停）；ip-api 只请求卡片实际解析的字段；路由切换会取消
  正在飞的探测，新路由不必排在旧探测后面。
* **分应用与 TUN 设置立即生效。** 保存分应用名单或 TUN 形态参数（MTU、CIDR、
  路由、IPv6、允许绕过、系统 HTTP 代理、计费网络）时，现在会就地重建 Android
  隧道，不再要求重启 Flrone。仅 reload core 会复用旧 TUN 描述符，允许/禁止名单
  和链路属性不会更新。
* **doze 唤醒后重置网络。** 从设备 doze 唤醒时，在解除暂停后执行 core 的网络
  重置；息屏期间发生的默认网络或 DNS 变化不再让已有连接一直卡到重启应用。
  重复的 doze 广播保持边缘触发，不会反复重置。
* **诊断包。** 日志页可导出一份结构化文本：应用/内核/设备信息、内存指标、
  最近崩溃记录、白名单设置摘要与脱敏后的日志尾部。凭据与订阅 URL 不会进入
  文件，保存时还会再走一遍原生日志脱敏。
* **空闲内存回收。** 退到后台时，若没有运行实例或隧道当前无流量，请求内核做
  一次轻量 GC 与原生分配器 purge；有流量的隧道不动。内核同时返回堆指标。
* **导入加固。** 外部打开的配置/备份文件只允许 content/file scheme，并用
  有上限的流式读取（文档 16 MiB、备份 64 MiB），超大文件在缓冲前就被拒绝。
* **更少的重建。** 连接卡片改看派生计数记录而非整个 feed；Dashboard 只对
  卡片布局变化响应，不再因任意偏好写入重建；Clash API secret 修复移出启动
  主线程。
* **小组件与通知。** 应用更新后重绘小组件，不再残留 "Connected"；速度文本
  完全相同时跳过 binder 调用。
* **出口查询 provider。** 选择的出口查询源现在也作用于 IP 测速批次，而不再
  只影响出口卡片。
* **签名。** 发布包在 v2 之外增加 APK Signature Scheme v3，为将来轮换签名
  密钥铺路。
* **出口卡片对齐 Bettbox。** 首页 IP 卡片优先使用 ip-api（按语言返回国家/地区/
  城市名），freeipapi 作为位置备用源；更宽的多源竞速与按路由缓存的机制保留。
  ipwho/geojs/ip.sb 对非原生/anycast 地址常返回组织注册地，因此只保留为手动
  选择的查询源，不再自动兜底；即使手动选中，其国家/地区/城市也会被
  ip-api 的边缘位置结果覆盖（ISP/ASN 仍来自所选源），国旗不会跟随 ASN 公司的
  注册国家。CN 码或“中国 + 台湾/香港/澳门”地区文本会归一化
  为 TW/HK/MO，位置行改为 `国家 · 城市`。同一 IP 的重复探测会沿用已有质量，
  自动事件不再重新评分；只有手动刷新才强制重新检测 IP 与质量。国旗使用内置
  Twemoji 字体，系统字体没有旗帜字形时不再显示成两个方框字母（字体
  Apache-2.0 / CC-BY-4.0 声明已加入许可证页）。
* **内置启动默认。** 全新安装从内置分流方案出厂：改写后的 6 条规则（DNS、私有
  IP、私有域名、FakeDNS 所需的 resolve、AI、China）就是默认全局规则表（路由页
  直接可见、可编辑；删除全部后表保持为空，不会重新回填），FakeDNS 与 DNS/TUN/
  端口默认值也对齐模板——DNS 对象默认开启，包含
  `dns-direct`/`dns-remote`/`udp-dns`/`fakeip` 独立服务器，国内查询走 UDP
  AliDNS、远端走 Google DoH、final direct，缓存 4096 条 / 2s 并持久化、预置
  ali/google hosts、TUN `172.19.0.1/30` + `fdfe:dcba:9876::1/126` 且开 IPv6、
  混合入站 7890、API dashboard 9090。已有设置与已有规则文档始终优先于这些默认值。
* **规则源收敛为 bett-rules。** geosite/geoip 目录只保留
  [bett-rules](https://github.com/appshubcc/bett-rules) 固定提交生成的 2,290
  条（blob-less partial clone，无 API token）。42 条兼容 tag、直链规则 profile
  与远程 profile 包全部移除；内置模板只保留 1 个 Flrone 自编模板（上游 Throne
  `routeprofiles` 的 4 个模板不再捆绑），只引用 bett tag，广告拦截改用
  bett-rules 的 category-ads-all。升级时 `seedIfChanged` 会替换旧
  `filesDir` 目录。
* **本地站点图标。** 流量统计改为抓取站点自己的 touch icon / favicon，用
  Flutter 引擎原生解码（含 ICO 内的 PNG payload），裁成 32–96 px 方图并缓存到
  `filesDir/site_icons`；不再使用 Google favicon 接口。失败结果记住一周，
  且不会向 localhost、私有网段或保留地址请求图标。
* **代理显示设置。** 移除「样式」（标签页/列表）切换，代理页固定使用标签页卡片
  外观；排序/布局/大小仍复用底栏 label-only 滑块，行为开关为 Prism 列表开关。
* **设置精简。** 设置页移除只需默认值的高级调参：DNS 缓存段与 underlying/reverse
  DNS、TUN 地址、NTP 端口/间隔/出站、Mux Brutal、HTTP/2 与 QUIC 调参、订阅
  TLS/HTTP 版本与自定义 HWID、工具箱测速超时/并发/URL。存储键与默认值不变，
  已有值继续生效；DNS 高级需求仍可用 `useDnsObject`。
* **UI 审查修复。** 应用级对话框改由根 Navigator 打开（不再使用 BannerHost 的
  context）；平板/TV 宽度自动启用 Prism remoteFocus；控制器错误使用 error 级
  banner；仪表盘布局保存失败与路由刷新丢弃会提示；批量更新超时不再把未完成配置
  计入成功。字号上限按产品决定保持 1.4。后续两轮：banner 与表单内联错误改为
  live region；小图标按钮恢复 48dp 点击目标（视觉仍为 28–32dp）；对话框关闭后
  右上角按钮不再保持隐藏；流量图表补充语义标签；测速对话框适配窄屏；`onPrimary`
  按实测对比度选择（全部内置强调色 ≥4.5:1）；零散圆角与等宽字号归入设计 token；
  Proxies、代理卡、设置、备份与外观页只订阅自己绘制的字段。
* **预置规则。** 路由页的规则按钮改为 FlClash 的快捷操作 sheet：除「私有/国内
  分流」外，还提供保留的 3 个 FlClash 预置（屏蔽 QUIC、防止代理回环、局域网
  直连），每个预置在添加前逐条展开其规则。选中项插入到策略规则之前，但保留开头
  的 `hijack-dns` 规则（追加在国内外路由之后会被先行匹配、永远不生效）；关闭
  sheet 后路由页右上角按钮保持，旧的文本批量添加对话框移除。
* **Bettbox 模式切换对齐。** 现有的“切换后关闭连接”设置现在也作用于出站模式
  切换，与 Bettbox v1.20.2 一致。
* **订阅自动更新改为 Bettbox 同款。** 自动更新只在应用前台运行：前台 24 h
  定时器 + 回到前台的补漏（5 s 延迟、60 s 节流）刷新已到期的订阅，保留
  1 分钟宽限，并在多个订阅之间间隔 2 s。WorkManager 后台轮询已移除；失败
  的订阅在下次前台重试，不再被推迟一整个周期。
* **单引擎收尾。** 删除已死的 service engine 类（`ServiceEngineManager`、
  `ServiceBridge`、`service_entry.dart`、`KernelProxy`）；内核在 UI 引擎的
  驱动中运行并 adopt 进程级 `NativeCoreOwner` 句柄。磁贴/开机原生启动若
  选择了「不等待规则集」，现在会由原生侧按 15/60/300 s 重试，不再留下空
  规则集。

**验证**：`flutter analyze --fatal-infos` 干净，1522 个 Flutter 测试通过，
671 个 JVM 测试通过且 JaCoCo 行覆盖 24.23%（地板 18%），19 个目录工具测试
通过，`assembleOssDebug` 通过，Go `mobile` 测试（排除既有的 Windows
`TestParseProfileRequest*` 路径转义失败）、profile corpus 与 config golden
套件、action/channel/platform/symbol 审计全绿。未做设备矩阵验证。

#### 4.17.5

配置生成已全部由 Go 负责：Kotlin ConfigGenerator 路径删除，Kotlin 原本能构建的
所有出站协议也补齐了。

**变更**

* **单一配置路径。** 服务驱动先调 `config.prepare`（随机 mixed 端口、dashboard
  端口避让、secret 修复、dashboard 解包、空 rule-set、延迟启动授权），再调 Go
  `configBuild` action。Kotlin 不再生成启动配置；ConfigGenerator、CoreConfigs、
  BoxInstance 及其只被生成器使用的模型/测试已删除。
* **全部出站类型。** tuic、juicity、trusttunnel、anytls、mieru、snell、
  shadowtls、独立 masque、openvpn(-client)、openconnect、ssh、naive 全部迁到
  Go，构建字节一致。tailscale 与 extracore 仍和 Kotlin 一样是 InvalidOutbound。
  新增覆盖测试锁定整个工厂类型矩阵。
* **测试配置也走 Go。** Kotlin 测速会话、探针和订阅过滤 DNS 查询改用
  `build_test_config` host call；未知类型按 Kotlin 原有 reason 跳过，不再拖垮
  整批。
* **Kotlin 出站模型整体删除。** 节点编辑器与群组内容导入现在只走 Go profile
  编解码（`profileNewOutbound`/`profileImport`/`profileNormalize`/
  `profileValidate`/`profileExport`）。40 文件的 `outbound` 模型、
  `FlroneNodeEditorLegacy`、`SettingsMapper` 与反射 proguard keep 规则全部
  删除；Go 拒绝即编辑器错误文案，不再有第二套 Kotlin 实现。chain、custom、
  autoselector 补上 Go 保存门，类型表单保持可用。
* **节点编辑器修复。** stored 校验补齐 vmess/vless/trojan/hysteria（TLS/
  transport 值、VLESS encryption 与 Vision、hysteria 端口/hop/obfs/realm、
  shadowsocks 2022 密钥与插件大小写），vless 节点可正常保存；`throne://add/` /
  `json://#` JSON link 可再次导入；部分导入保留可解析条目；`profiles.relay`
  回复不再触发 `Unsupported value: 'kotlin.Unit'`。
* **订阅与选择器安全。** 部分导入的订阅 body 会保留无法解析条目的旧行，不再
  删除对应节点；下载期间的用户编辑通过 revision ticket 在应用前识别并丢弃过期
  结果。选择器状态改为读取运行中的内核（phase、计数、排名成员），删除成员时
  同步剪掉 selector 的 `pool`/`last_built`/`pinned_id` 引用。
* **Corpus 门禁。** 冻结的 profile corpus 现在对 export/import/validate/
  migrate 全部做字节比较（不再只比空模板）；本轮据此发现并修复了
  shadowsocks 分享链接丢失 multiplex query 的问题。
* **构建。** 内容 stamp 覆盖 schema/routeprofiles/dashboard 与 kernel/AAR；
  无签名 Gradle 构建启用 configuration cache，签名 release 显式关闭；跳过
  未发布的 x86 CMake ABI。
* **Golden 覆盖。** Kotlin oracle 删除后冻结了 56 个启动配置 fixture 与 5 个
  buildTest envelope；Go harness 做字节比较，`config_golden.py` 校验 fixture、
  信封与 SHA-256。
* **顺带修复。** A15 不再要求已废弃的 routeId；每用户 mixed 端口在构建前落盘；
  selector 中被核心拒绝的成员会剔除；Java-only 正则直接报错；IDN punycode 与
  宽松 duration 语法与 Kotlin 对齐。
* **JSON 编辑器 schema。** Flutter JSON 编辑器自带一份 sing-box schema，此前
  只刷新了 app 侧那一份：1.4.5 内核之后编辑器落后 196 个节点，还会提示已删除
  的字段。`--only=schema` 现在同时写两份、`--check` 比对两份；CI 把
  ThroneCore 放到 AAR 之前并显式同步，编辑器始终与随包内核一致。
* **内核 1.4.5。** 上游 pin 升到 Throne `46e0691a`（sing-box 基座 `d1ea6bc3`），
  用 Go 1.27.4 构建。自维护的 `sing-box-ext` fork 重基为 `v1.15.0-ext.11`
  （保留 VLESS encryption、XHTTP、mKCP、REALITY）；上游 `core/mobile` 与
  `core/gen` 无改动，桥接 overlay 无需调整。测速未测得速率现在显示 N/A，
  上传 body 加大。

**验证**：`flutter analyze --fatal-infos` 干净，1259 个 Flutter 测试通过，520
个 JVM 测试通过（模型 oracle parity 测试随模型删除，字节门禁由 Go 测试与冻结
profile corpus 承担），`assembleOssDebug` 通过，Go `mobile` 测试（排除既有的
Windows `TestParseProfileRequest*` 路径转义失败）与 56/56 + 5/5 golden 通过，
action / channel / platform / settings / legacy / FFI / core-patch 审计全绿。
未做设备矩阵。

#### 4.17.4

连接页与流量账本改为直接读内核，不再经过回环 Clash API。

**变更**

* **内核连接 feed 取代 HTTP 轮询。** 新增三个 action-bus 方法
  `connectionsWatch` / `connectionsClose` / `connectionsCloseAll`，读取内核
  自己持有的同一个 `trafficcontrol.Manager`。行数据（id、时间戳、地址、进程、
  链路、规则与累计量）由核心组装，每秒速率由核心按累计计数器计算，关闭环保留
  最近 200 条，再以 `connections` 推送发出。页面只在屏上时请求行（1.5 s）；
  被覆盖或关闭即停止订阅。空闲隧道完全相同的行只发一次，不再每 tick 重发。
* **流量分摊移入核心。** `trafficDeltas` 每 5 s 由实时连接与核心关闭环算出；
  两次 tick 之间打开又关闭的连接现在能从关闭环补上——旧的 5 s HTTP 轮询会
  完全漏掉它。hosts/nodes/rules/apps 的 top-128 形状不变，账本与已存文档
  无需迁移。
* **连接页不再有 API 开关。** 空状态只剩“隧道未运行”；Enable / Reload 提示、
  可达性探测和端口诊断全部删除。关闭单条或全部连接都经 action bus 操作同一个
  tracker（`closeAll` 仍会重置网络管理器，与旧 Clash API 行为一致）。
* **Kotlin 侧 feed 退役。** 删除 `ConnectionsSampler`、`TrafficAggregator`、
  2 秒连接数轮询以及 `connections.*` / `trafficStats.watch` 通道臂（含测试
  约 740 行）。`FlroneApi` 只保留可选的 Clash API 客户端用于原地切换节点；
  `enableForLiveSelection` 在用户从未关闭控制器时保留这条快速路径。仪表盘
  连接数改由驱动的 FLS1 状态帧提供。
* **请求页状态条不再压到悬浮栏下面。** 页面固定的分段控件原本从 body 顶部开始
  排版，落在状态栏下；列表又重复加了一次 app bar inset，导致状态条与第一张卡片
  之间出现大块空白。现在由状态条承担页面顶部 inset，列表紧贴其下开始。
* **订阅生命周期。** Dart 串行化并去重 watch 请求，服务引擎重连后自动重发；
  未变化快照不发；新的行订阅会重置核心的速率窗口并立即发一次快照。

**验证**：`flutter analyze --fatal-infos` 干净，1069 个 Flutter 测试通过，
Go `mobile` 测试通过（排除既有的 Windows 路径转义失败
`TestParseProfileRequest*`），JVM 测试与 `assembleOssDebug` 通过，
action / channel / core-patch 三项审计全绿。

#### 4.17.3

本轮把随包的 Prism UI 同步到上游 `cae9a435`（v0.1.3 标签之后 44 个提交，
2026-11-25），并跟进应用侧的连带改动；基线记录与文件清单同步更新。

**变更**

* **Prism UI：iOS 27 内嵌分组列表。** `list.dart`、`list_selected.dart`、
  `list_row.dart`、`list_text.dart`、`metrics.dart` 改为在一处按文本缩放
  计算行高：卡片触摸目标不再挤进行内、文字放大时短行保留内边距、行高由
  内边距与文字共同决定、分隔线起点跟随列表 inset。列表从 `ListTextScope`
  读取标题/值/副标题样式；应用里重复的 `ListRowValue.listValueStyle`
  扩展已删除，改用 kit 的 `context.listValueStyle`。
  `PrismReorderableListView` 的脚注改为字符串（`footer: '…'`），不再是
  组件。

* **新增共享模块。** `ConnectedButton`/`ConnectedButtonGroup`/
  `ConnectedButtonBar`、`ProportionBar`、`ListTextScope`、`RouteScope`、
  `TableLayout` 均已入库，`prism_ui.dart` 与上游 barrel 一致，149 个 kit
  文件全部在树。应用暂未绘制这些组件，随同步一并引入。

* **转场与导航。** 延迟 push 在拖拽返回开始时预快照卡片路由，被覆盖的
  卡片路由只裁剪露出的条带（前缘过度拖拽期间不裁剪）；页面查找自己的
  路由不再依赖是否被覆盖；等数据的页面先出 spinner 再推入。导航 dock
  按 iOS 27 重做目的地间距与指针命中，五个目的地止于最宽 iPhone 的
  一行宽度。

* **菜单与视觉效果。** 弹窗菜单项新增 `detail` 尾列（次要色、tabular
  数字，参与菜单宽度计算）。折叠分组在 iOS 轮廓弹簧上整体展开、无动画
  折叠时直接落位、计数裸排。液态玻璃 shader 与 capture 取上游当前的
  边缘/面板处理。

* **合并方式。** 21 个文件直接取上游，16 个走三方合并（其中
  `card.dart`、`list_selected.dart`、`bar_item_presence.dart`、
  `segmented_control.dart` 四个手工解冲突），5 个缺失文件补入。两处本地
  补丁因上游做了同样的修复而删除（`segmented_control.dart` 的
  reduce-motion 时长）；其余全部保留：`pressTint`/`statesController`
  的无状态行、悬浮 bar item 的绘制期 `shouldPaint` 门与
  `LiftedBarItemScope`、弹窗对悬浮项的锚点回退、shader 资产路径、以及
  Flutter 3.47 需要的 `rendering.dart` 导入。`appBarActionInset` 增加
  context 参数，应用自写的 scaffold 调用点已跟进。

* **验证。** 在与 CI 一致的 Flutter 3.50.0 上 `flutter analyze
  --fatal-infos` 干净、1039 个组件/单元测试全绿。分段控件的动效测试改为
  检查新的比例药丸（`TweenAnimationBuilder<Rect?>`），仍然 250 ms、减弱
  动效时为零。用 3.47 SDK 构建会按旧版 `test_api` 改写 `pubspec.lock`，
  提交里保持 3.50 的解析结果。

* **项目统一改名 Flrone。** GitHub 仓库改为 `yuedaochangmendian/flrone`（旧 URL
  自动重定向），本地检出迁到 `E:/hu/work/flrone`；142 个 linked worktree 的 gitdir
  已改指新路径，旧路径的临时 junction 已删除。`UpdateChecker.REPOSITORY`、
  About 页、README 徽章、AUTHORS、SECURITY、Issue 模板以及发布/治理/本地构建
  脚本共 17 个文件已改为新仓库名；Android 包名保持 `com.throneflclash` 不变。

* **本地构建脚本适配迁移后的工具链。** `local-env.sh` 在导出前归一化 Windows
  风格的用户路径（JAVA_HOME/ANDROID_HOME/NDK 转 MSYS 形式，GRADLE_USER_HOME
  转正斜杠），持久变量位于 `E:\hu\toolchain` 时 keytool/apksigner 不再失败。

* **两处手写的 Prism 克隆改用 kit 原组件。** 仪表盘出站模式行改用
  `ConnectedButtonGroup`/`ConnectedButton`，内存卡的占比条改用共享
  `ProportionBar`，两个克隆文件/类已删除；几何与动效不变（组间距 3 px、
  选中动画 240 ms、8 px 条高 + 2 px 间隔）。自动选择器的可见性轮询改用 kit 的
  `routeOf` 而非 `ModalRoute.of`，被覆盖页面不再触发重建。Prism 同步时已删除
  应用侧的列表文字 helper，且目前没有需要可调列宽的表格页，`ListTextScope`
  与 `TableLayout` 暂不接入。

* **界面不再因无关内核 tick 重建。** `BoxController` 按 `BoxAspect` 发布变更源，
  23 个 Riverpod 字段 provider 只订阅能改变自己的 aspect，不再挂在 all-aspect
  桥上；设置、测速与配置页剩余的宽 `watchBoxState()` 已收窄为标量 provider。
  Proxies 页改为订阅测试会话的结构摘要（running + `id:phase`），不再 watch
  整个 5 Hz 会话 map，进度帧不再重绘整页。新增 `rebuild_isolation_test` 固定
  这些边界。

* **高频桥数据改为紧凑格式。** 1 Hz 状态快照改为 81 字节 `FLS1` 二进制帧
  （JSON 返回值保留给心跳，JSON 推送保留为兼容 seam）；测速进度每个 tag 首帧
  发全量、之后只发变化字段，Dart 合并回全量后交付；出站节点表按 state 版本
  缓存。启动时重复的 `updateNotificationChannels()` 已删除。

* **控制面恢复单一来源。** 删除死掉的 `speedTestSessionVisible` action-bus
  方法；界面的 feed 可见性信号仍留在 `groups.testSession.visible` channel 上，
  没有内核也能工作。出站节点表不再回退到第二条 `groups.nodes` channel 读取
  同一份 Dart 拥有的 `profiles.json`：文档缺失现在是明确错误，而不是静默空
  选择器。`ffiMode` 仲裁门与 channel/kernel 日志合并保留（两者仍在用）。

* **service engine 自动回收 Go 堆。** 内核停止后，或 Go 运行时保留超过
  512 MiB 且空闲堆占比超过 25% 时，service engine 最多每分钟执行一次完整
  `forceGC`；UI 内存卡仍只做展示，既有 `onTrimMemory` 路径不变。任何失败
  都不会阻塞停止/重载。

* **规则编辑改为增量同步。** `getGlobalRules` 返回 `version` + `etag`；
  编辑器按加载时的版本发送一次 `saveGlobalRulesPatch`（新增/修改/删除 +
  显式顺序），不再把整张表传回。base 过期时返回当前 version/etag，编辑器
  把外部改动合并进草稿并提示复查，而不是静默覆盖；备份恢复会递增 revision。
  文档为 schema v2（v1 仍可读）。200 条、46 字段的规则表一次编辑的往返从
  ~286 KB 降到 ~1.6 KB。

* **内核构建支持可选的 PGO。** `build-cshared.sh` 接受 `PGO=auto`（使用
  补丁检出中的 `core/cgoentry/default.pgo`）或 `PGO=<路径>`；用生成的
  profile 显式构建可成功，但不提交任何 profile，默认构建不变。
  `docs/perf-kernel.md` 记录了 arm64 采集流程与采用前必须完成的 3 轮
  吞吐/CPU 对比。

* **内存卡片改为一行。** App/内核图例合并为一行、数值过长省略，
  `(runtime)/(host)` 限定从卡片与详情分区移除。导入订阅的默认更新间隔
  改为 1440 分钟（编辑器保存时保留 15 分钟下限）。

* **架构审查清理死面。** 删除孤儿 GroupSettings 页及其 Kotlin 后端、
  请求检查遗留 `http_message`、8 个无调用 `BoxController` wrapper、
  死 `boxChanges`/`boxState` provider、`RequestsPage` 别名、3 个无生产者的
  UI 事件、`FlroneActions` 接口、`RouteShare`、两个无调用 profile helper
  以及 5 个无人读取的 capability 标志。`channel_audit` 现在覆盖
  service-engine 的 `host.call` 边界与全树 channel，架构文档不再把已删代码
  写成现状。

* **生成桥可复现。** `bindgen.py` 的运行时模板现在逐字节生成检出的
  `bridge_runtime.go`（4 槽回调表与 platform-request 路径、FLS1 状态帧、
  测速增量帧、日志泵），另外五个生成物也能经 bindgen → gofmt → prune
  全流程复现。新增 `bindgen_check.py` 门禁（CI 运行），模板漂移直接失败。

* **Kotlin 宿主不再暴露第二内核所有权面。** 删除无调用的 `CoreInstance`
  pause/wake/reset/auto-selector/status 方法与对应 `host_call` 分支，以及
  未使用的 `LiveStats` recorder；`BoxInstance` 收敛为 `FlroneKernel` 使用的
  config-capture helper。仅测试使用的 `PlatformRequestRouter` 镜像替换为可注入
  依赖的 `PlatformRequestDispatcher`，测试直接驱动真实路由；死掉的
  `service.reload` host 臂、空 capability-prefix 机制与 call-site 圆角字面量
  一并清理。

#### 4.17.2


本轮：内核升级到当前 Throne pin、日志页精简为阅读与导出、连接页改名为
Requests，并整理更新流程。

**变更**

* **内核：Throne `bdc8be00` + `sing-box-ext` v1.15.0-ext.10。** fork 在新
  Throneproj 基座上重做，保留 VLESS Encryption、XHTTP、mKCP、Juicity 与
  ML-DSA REALITY，并移除已删除的 `sing-tun/dnsinfo` 依赖。core overlay 改为
  rebase 而非冻结旧文件，因此 `QueryConnectionCount`、URLTest `inconclusive`
  以及扫描/WARP/VPN 认证 RPC 都保留，并用无 Xray 的兼容 shim 维持 fork 的
  Android 接口。三 ABI 的 c-shared 库从全新 checkout、使用已发布 tag 重新构建，
  sing-box option schema 同步重新生成。
* **连接页改名 Requests，第一阶段。** 保留原路由与 feed 生命周期，页面标题改为
  Requests：行按分钟分组并显示条数，All/Active/Failed 分段控件按当前搜索结果
  实时计数，关闭的请求显示持续时间与 payload 中可能携带的失败原因。搜索、
  应用/出站/规则/协议筛选、暂停/恢复与 route-motion hold 均不变。当前内核只提供
  `closedAt`，所以 Failed 暂等于 Closed；原因解析已留出后续 host 字段的接口。
* **日志页只保留阅读与导出。** 删除 lifecycle / UI 卡顿记录（FrameWatch 的常驻
  帧回调与 25ms 循环）和页面「记录等级」选择器；两个 tail 统一使用
  「General → Logs」等级，不再有独立 logcat 等级需要同步。保留搜索、级别 facet、
  5,000 行尾部（暂停时 10,000）、结构化路由/拨号行、上翻暂停、清除与导出。
* **更新入口与发布说明。** 整洁后的 About 页只保留版本徽章作为检查更新入口；
  没有 APK 的发布改为打开发布页。更新对话框读取 tag 上的两份 changelog，
  以 README 式「简体中文 · English」并排展示，过长时在 Show more / Show less
  后折叠；GitHub Release 正文使用同样的语言导航，两个 `<details>` 默认都折叠。
* **配置/节点切换。** 两个模式合并为跟手 `PageView`，顶栏切换为 300ms easeOut
  滑入并闪光 700ms；节点顶栏同时保留切换与排序，排序作用于当前节点列表。
* **被覆盖页签的运行时钟停表。** `TickerMode` 停不了普通 `Timer`；状态卡现在
  读取 `PageActivityScope`，被覆盖时停止、返回时重新同步。
* **升级工具。** `core_pin_report.py` 报告 pin/ext 漂移，`docs/core-upgrade.md`
  记录 overlay、ext 与三 ABI 门禁。
* **新内核 action。** 现有 action bus 新增 `batchTraffic`（一次读取多个 tag 的
  计数增量）、`setScreenOff`（自动选择器探测跟随应用生命周期）、
  `queryConnectionCount`。批量流量与连接计数 API 已暴露但未切进 dashboard
  （当前使用 Status 快照与 host push）。URLTest `inconclusive` 不跨移动端桥接，
  因此未展示。
* **VPN 登录。** OpenVPN/OpenConnect 的认证挑战以 Go → Dart `vpnStatus` 推送
  到达，按 credentials / secret / message / open-url / form / browser 六类弹出
  表单，带掩码字段、有效期与提交/取消；dashboard 提示可重新打开排队中的挑战。
  答案不记录日志、不持久化。
* **工具页整理。** 一次性「网络检查」彻底删除（Go action、Dart facade、页面、
  测试、入口与词典）。网络工具箱改为三张真工具卡 + 一个「工具设置」页收纳九个
  参数；三行的 Advanced settings 壳页删除，入口下沉到 Core。Tools 入口改称
  Requests，Backup / Access control 按宿主 capability manifest 显示。连通性测试
  设置改为整页推入（顶栏与上级一致），工具卡右下角的装饰性角标删除。
* **内核内存计量与释放。** 内核新增 `runtimeMemory`（Go 堆/栈/运行时开销、
  进程 RSS、GC 次数与协程数）与 `forceGC`（轻量 `runtime.GC()` 或完整
  `FreeOSMemory`，默认完整）。Memory 页不再把 Android 的 native PSS 当作内核，
  改为「应用 / 内核（Go 运行时）」拆分；释放按钮同时 Trim ART 与 Go 堆并回报
  释放字节数。Android 的 moderate Trim 走轻量回收，complete/低内存走完整回收。
  内核在重建配置前先 GC，启动后与最后一次停止后再把页归还 OS，切配置不再让旧
  堆长期驻留。
* **Doze、日志与测量。** `setScreenOff` 恢复为只降 auto-selector 探测频率；设备
  doze 改为独立 `setDoze` action，由 Android 的息屏 + DeviceIdle 状态驱动（3 秒
  防抖），Pause/Wake 当前实例并跨新实例保留状态。Go 日志 sink 的
  info/debug/trace 仅在日志页打开时推送，可见性写入串行化，快速开关不会把 sink
  卡在 verbose。`tools/perf/kernel-memory.sh` 在真机采样 PSS/RSS/线程/CPU，
  `docs/perf-kernel.md` 记录三组场景与读法。
* **生命周期与发布硬化。** BootGate 在预热/复用引擎上也能拦住被阻断的自动启动；
  `DefaultNetworkListener` 隔离单个 listener 异常；本地 DNS 交换改为 5 秒有界等待
  与一次性完成；VPN 认证 watcher 按每次内核运行重新 arm，系统 Back 会取消挑战；
  WebDAV 清除写入 tombstone 并清空 legacy 行。core patch 审计在暖缓存也运行，
  预览重发拒绝指向其他 commit 的 tag，预览清理只限当前版本线，F-Droid prebuild
  改用固定快照并补 dashboard slim 步骤。
* **Phase 1/2 硬化。** action 请求把调用方超时透传到服务引擎；`forceGC` 必须显式
  指定完整/轻量；缓存的引擎无法投递 start 时标记失败并在下次启动重建；畸形
  action wire 本地报错。内核把生命周期与 GC 边界串行化，删除规则 id 位置回退，
  Setup 全局加锁。Android 在突然销毁时关闭 TUN fd，粘性重启保留 silent 启动
  标志，接口重试移出回调线程，JNI 平台请求统一 guard，快捷方式只信任
  桌面/系统调用方。settings overlay/restore 事件、auto-selector pin 刷新、
  文档原子写与备份预览 nodes 均已修复。日志页增量合并，Connections 缓存分钟桶
  并按 id 索引详情，Connectivity 串行执行，被覆盖页面停止采样。
* **文档/CI。** 新增 F-Droid flavor 编译门禁，service/events 通道预算改为精确
  枚举，修正 ext.10/日志环/工具链文档，并记录 branch protection 操作步骤。
* **旧 Room 迁移链删除。** 对退役 `sager_net.db` 的一次性读取
  （`LegacyRoomReader`、`data.legacyRows`、`SettingsJsonStore` 的旧库种子）以及
  Dart 迁移/修复路径（`migrateConfigurationsFromRoom`、`fromRoom`、
  `reMigrateFromRoom`、备份页的「从 Room 重建」）全部移除。文档缺失现在就是空
  文档；从 Room 时代旧安装升级不再自动迁移（`.thrbackup` 恢复仍是支持路径）。
  THRN 备份容器链路不变；退役审计把上述符号的回归视为硬失败。
* **冗余结构删除。** 重复的 UI 设置文档层（`ui_settings.json`/`preferences.json`、
  `LegacyDocumentSeed`）移除：`HostFactsStore` 只负责 `host_facts.json`，
  `settingsWire` 直接读 SharedPreferences + Throne settings。WebDAV 旧账号 fold
  与 tombstone 随 Room 链一并删除。未使用的 `batchTraffic`/`queryConnectionCount`
  action、`dashboardReleaseMemory` 别名与死 `throne_suspend` C export 删除
  （22 actions / 34 live exports）。

**测试**

* 全量 1039 用例通过，`flutter analyze --fatal-infos` 零告警（旧库迁移测试随链路
  一并删除，声明数下降），JVM 单测全绿；
  三 ABI c-shared 库使用已发布的 ext.10 tag 重新构建；contract、symbol、action、
  settings、channel 审计全部通过。新增测试锁定双语更新对话框、被覆盖页时钟、
  Requests 分组与状态 facet、节点顺序排序、Doze 真值表、BootGate 启动矩阵、
  网络监听/DNS 完成助手、VPN watcher、WebDAV 清除 tombstone、引擎 liveness、
  action 超时透传、日志增量合并、Connections 缓存、Connectivity 串行队列与
  显式 dashboard/内存契约。

#### 4.17.1

全局规则表的编辑闭环补齐。

**修复**

* **返回不再丢未保存编辑。** 规则页在内存列表旁保留一份已保存基准，并用 `BoxEditGuard` 拦截系统返回/关闭：有未提交改动时先弹确认；保存成功后重置基准。
* **每次删除保留自己的撤销快照。** 连续快速删两条时，旧 banner 曾恢复成「后一次删除前」的列表、反而丢一条规则；现在每个 banner 各自捕获自己删除前的列表。
* **慢响应不再覆盖新编辑。** 加载带 generation 令牌，保存会让在飞的加载失效，加载/保存期间所有编辑入口一并禁用。
* **排序手柄不再误导。** 规则列表是普通 Column、没有可重排祖先，`SortHandle` 看着能拖其实无效；已移除，行内「上移/下移」菜单是唯一且可用的排序路径。
* **规则字段保存前校验。** 舍弃外部导入后只能手工输入：IP CIDR、端口与端口范围、各类正则、override 端口与 fragment fallback delay 现在按输入校验；失败时在页面内联指出字段与违规值、保留已编辑内容并阻止保存，7 个纯 Dart 测试锁定校验行为。
* **分组设置选择器回调加守卫。** `await showOptionSheet` 的结果只在页面仍挂载时写回，与 test panel 既有守卫一致；规则集选择器的注释改为如实描述「目录不过滤、URL 合法性由内核负责」，新增的校验字段名已补中文。

**测试**

* 新增 3 个 widget 回归（逐次删除撤销、未保存离开确认、保存后无提示离开）；全量 954 用例通过，`flutter analyze --fatal-infos` 零告警。

#### 4.17.0

路由收敛为一张表：不再有分组、导入入口与旧格式回退。

**调整**

* **唯一全局规则表取代路由分组。** 内核只持有 `documents/global_route_rules.json` 一份文档，Go 是唯一写者，保留 `{version,name,rows}` 信封与原子写（临时文件 → fsync → rename）。路由页从「配置卡片列表」变成「一张规则列表」：新增、编辑、排序、禁用、批量添加、删除撤销都作用于这一张表。13 个 route action 收敛为 3 个（`getGlobalRules` / `saveGlobalRules` / `deleteGlobalRule`）；按配置划分的规则表、当前档标记、配置 CRUD、远程配置更新器、订阅路由绑定与逐配置停用开关一并删除。
* **构建不再依赖落盘的路由配置。** `RouteManager` 恒从内存内置的 Default 档出发并挂上全局规则，`ConfigGenerator` 依旧生成 `route.rules` / `route.rule_set` / `route.final`，无需 `route_profiles.json`。上游内核 pin 不动——其 Android 构建只编译 `core/mobile`，不含桌面 C++ 的 `RoutesRepo`。
* **舍弃从外部导入。** JSON / sing-box 片段导入、DNS 规则导入、内置国家预设下载与分享链接编解码全部移除，规则只能在编辑器里创建。
* **不兼容旧格式。** 升级时若仍带 `route_profiles.json` / `route_rules.json`，按空表启动；旧备份里的按配置规则不再合并，容器没有单表时保留现有规则不动。ADR 0006 的 Room→文档迁移（profiles/groups/settings/markers）照常保留——那是用户数据，不是路由导入。
* **契约与文档同步。** 重新生成 `settings_schema.go`（141 键）、`action_contract.py` 把 Go/Dart 钉在 3 个 route 方法、`channel_audit.py` 去掉 `state.setCurrentRoute`、`legacy_reader_audit.py` 改为禁止任何路由文档迁移；路由规格、签名策略、贡献指南与路线图均改为单表描述。

#### 4.16.4

全面体检修复轮：数据安全、构建正确性与几处陈旧边角。

**修复**

* **系统自动备份不再承诺保存不了的数据。** ADR 0005/0006 已把全部活数据迁到 `<filesDir>/documents/` 下 Dart 持有的 JSON，但备份规则仍只白名单早已退役的 `sager_net.db`——全新安装根本不会生成该文件——云端恢复会静默地什么也没恢复（还可能带回旧版明文凭据）。现在禁用自动备份，App 内 `.thrbackup` / WebDAV 备份仍是受支持的路径；一并删除残留的 `androidx.room.MultiInstanceInvalidationService` 声明。
* **目录刷新不再丢失唤醒。** `FlroneBridge.scheduleRefresh` 把「检查 isActive」与「launch」分成两步，且排空循环最后一次检查之后、协程结束之前到达的通知会被记下却无人消费。新增单锁的 `RefreshDebouncer` 统一持有在飞/待处理标志，并配 JVM 测试覆盖并发合并与结束窗口。
* **CI 与发版重新看见改名后的模块。** 两处路径过滤仍写 `bboxmodel/`，而品牌整理已将其改为 `flronemodel`；只动该模块的 PR 会跳过构建与发版。新增 `workflow_path_audit.py` 逐个核对 Gradle 模块与两处过滤，防止下次改名再次漏改。
* **Gradle 9 wrapper 升级从源头拦截。** AGP 8.13.2 依赖 Gradle 的 `InternalProblems` 内部 API，该 API 在 Gradle 9.6.0 被移除，升到 9.9.2 的 dependabot PR 让「Unit tests and debug build」变红。`dependabot.yml` 现在忽略 wrapper 的 major 更新，直到插件栈完成迁移。
* **routeprofiles 快照可复现。** CI action 此前抓的是 `rule-set` / `profile` 两个分支的移动 HEAD；现在与 `THRONE_CORE_REF`、`DASHBOARD_REF` 一样钉到固定提交（`SRS_REF` / `PROFILE_REF`）。
* **迟到的异步结果不再触碰已销毁的 Flutter 页面。** 路由导入的剪贴板粘贴、test-panel 三个选择器、更新徽章检查都在 `setState` 前加了 `mounted` 守卫；后续检查确认已是最新时会清掉悬挂的「有更新」提示；清空日志会报告失败而非静默吞掉；「更新全部」按配置名统计成功数，无名报告不再拉低计数。每条路径都有 widget 测试。
* **陈旧标识与死代码。** 关于页改为致谢 FlClash 0.9.4（去掉写死的 0.9.2 commit），日志导出改名为 `Flrone.log`；删除无生产调用方的 `decodeJsonInBackground`、从未赋值的 `Timer? _poll` 与 `DESTINATION_LINE`。

**文档**

* `SIGNING-POLICY.md` 改为描述真实的单一发版路径（`workflow_run` 自动预览 + 显式 `stable-release.yml` 转正），不再写已废弃的 `workflow_dispatch` / `PUBLISH` / 推 tag 触发；`CONTRIBUTING.md`、工具链说明、路线图与治理清单同步到 Flutter 3.50.0、已恢复的正式版发布与当前基线。

#### 4.16.3

路由界面从编辑页返回后，右上角菜单不再跳位。

**修复**

* **从编辑界面返回后，右上角菜单不再跳位。** 页面转场期间，工具栏操作按钮会被抬升到根 Overlay；抬升副本的子节点在 Overlay 原点布局、仅按槽位绘制。从该副本打开的菜单会以错误的锚点位置出现，并在工具栏落定后移动。现在抬升副本内的锚点按「未解析」处理，回退到工具栏末端，菜单直接出现在右上角按钮处并保持不动；标题菜单不走该标记，仍按标题位置锚定。

#### 4.16.2

日志页从上到下重新可读。

**修复**

* **日志删除会清空两条流。** 顶部操作现在会同时清空内核 `core.log`（含进程内 FFI 内核行）与 Android logcat 环（确认一次），不再只清 logcat；任意一条流有内容时按钮都可用。
* **日志列表从悬浮栏下方开始。** 行不再滚到标题/搜索栏下面；页面在列表上方保留顶部 inset，反向列表仍会打开在最新一行。
* **每行重新显示级别标签。** `trace`、`debug`、`info`、`warn`、`error`、`fatal`、`panic` 以紧凑标签显示；warn/error 使用对应色调，长日志可快速扫读。
* **日志列表改用 Flutter 标准 `ListView`。** 外部 `SuperListView` 是应用里唯一的非标准列表引擎，其内部在空表/重建路径上有多处空断言；标准懒加载列表覆盖同样的有界环形缓冲，不再走该路径。滚动提示同时为空行快照加了保护。

#### 4.16.1

订阅卡片从拉取到详情展示的剩余链路收紧。

**修复**

* **保存进行中再次修改不再丢失。** 配置页的 500ms 防抖在上一笔保存未完成时会排队一次后续保存，而不是直接返回；保存期间输入的名称、URL 或开关改动仍会送达宿主。
* **订阅保存只在 URL 变化时刷新。** 改名、切换自动更新或修改间隔不会再下载一次订阅正文；每次订阅保存后仍会重新排期自动更新。
* **详情页配额直接读原始字节与到期秒数。** `trafficUsed` / `trafficTotal` / `expiryAt` 取代对宿主本地化字符串的反向解析，剩余量、到期日与「永久」不再受 locale 或精度影响；预格式化字符串只作为旧宿主的回退。
* **到期胶囊按标题实际宽度让位。** FlClash 的规则（标题被压到不足半行前先隐藏胶囊）改为实测标题与胶囊宽度，不再使用固定 160dp 阈值。
* **无 `Content-Encoding` 的 gzip/zlib 订阅正文会被解压。** 面板不声明压缩头时不再把乱码交给解析器；解压后 128 MiB 上限用于拒绝压缩炸弹。
* **`Content-Disposition` 作为订阅名称回退。** 命名顺序变为 `Profile-Title` → `filename*` / `filename` → URL host，与 FlClash 的回退顺序一致。

#### 4.16.0

配置与代理界面跟进 FlClash 的 Prism 布局。

**调整**

* **订阅卡片按 FlClash 显示。** 到期日变成书名旁的胶囊（`YYYY-MM-DD`，主色；过期后错误色），副标题是已用 / 总量（`175.5GB / 200GB`，一位小数、数字与单位间不加空格），右侧仍是更新时间和选中标记。宿主新增原始 `trafficUsed` / `trafficTotal` / `expiryAt` 字段，卡片不再解析本地化字符串；没有配额的订阅回退显示远程 / 本地。
* **配置页直接编辑。** 名称、URL、自动更新与间隔都在页面上编辑，文本 500ms 防抖保存、开关立即保存；右上角铅笔按钮移除，只保留订阅刷新。校验错误与保存失败都留在页面上提示。
* **代理显示设置改为 Prism 表单。** 设置以带标题的表单 sheet 打开（不再有空白大额头），每个互斥选项使用整行 `SegmentedControl`；连通性页的分类筛选改用 Prism `Chip`，不再是 Material `FilterChip`。

#### 4.15.1

4.15.0 预览线转为正式版：连接/仪表盘修复、单节点导入与 REALITY 修正、Bettbox 网络工具箱、订阅卡片增强，以及一次覆盖自有代码的词汇与品牌整理。

**修复**

* **路由卡片的编辑/更多按钮不再漂移。** 它们此前相对整张卡片垂直居中，列表加载后才到达的远程信息行、以及刷新时出现的进度条都会让卡片变高，按钮随之向下漂移。现在按钮固定在标题行上，卡片内容增长不会再移动它们；新增布局测试把动作按钮钉在标题中线。
* **所有 bulk 事件都是 0 字节。** Flutter 3.50 的 `StandardMessageCodec.encodeMessage` 返回的缓冲区位置在字节之后（分配、写入后直接返回，没有 flip）；`BulkWire` 从当前位置读取，导致连接列表与 logcat 流永远以空载荷发出。最初表现为裸的 `Message corrupted`；4.15.1 改为丢弃无法解码的帧后，连接页就只剩下空列表。编码器现在会归一化缓冲区（仅在无剩余时 flip），并新增 JVM 测试用同一编解码器解码产物（同时验证没有尾部垃圾）。
* **连接列表为空时会说明原因，并可一键修复。** 页面向宿主查询 `connections.state`：隧道未运行会直接说明；Clash API 被关闭时给出一键「启用」（写入端口并重载内核）；已启用但无响应时显示地址、端口与 HTTP 错误并提供「重试」。宿主在 API 关闭时不再发请求，并保留轮询器最近一次失败原因供状态展示。
* **坏帧被丢弃，而不是显示「Message corrupted」。** 连接与日志的字节载荷在到达时先复制（编解码器返回的是事件信封的视图），解码失败的帧按每种流只记录一次诊断、不再每个周期弹一次横幅；宿主在编码结果为空时也不再发送空帧。下一轮 1.5 秒采样会整表重建连接列表，单个坏帧的代价只是一次刷新。
* **单节点导入会落在节点页，并在重启后保持选中。** 配置表单不再要求选择目标分组（宿主总会把单个导入节点放进单节点容器），并在表单关闭前切到节点页；代理页不再用旧的按配置记忆覆盖宿主选择，节点页也会写入同一份记忆。
* **编辑单节点会保留原协议。** 裸的 typed outbound 会作为单个节点解析，而不是被包装成 Custom 配置，保存后类型不再改变。
* **REALITY 使用独立 X25519 share 派生 auth key。** Xray 与 sing-box 服务端在 ClientHello 同时带独立 X25519 与 hybrid X25519MLKEM768 时，使用独立 share 派生密钥；内核之前优先 hybrid，与参考实现不一致。现在按 Xray 客户端的顺序（`Ecdhe` 优先，缺失才用 `MlkemEcdhe`），失败日志会写明使用的 share。
* **REALITY 支持早于 ML-KEM 的指纹。** Xray-core v26.9.8+ 服务端要求 hybrid X25519MLKEM768 keyshare；只有 Chrome 预设自带。firefox / safari / ios / edge / android / 360 / qq（或 `random` 抽到它们）会收到 fallback 证书并报 reality verification failed。现在会向这些指纹的 ClientHello 补入该 group 与 keyshare，其余保持不变；纯 TLS 1.2 预设与 randomized / custom 回退 Chrome，失败日志附带 fingerprint。
* **重复的「默认」分组会被接管而不是新建。** 文档在最后一个分组被删除时会补一个无名分组，它显示为「默认」但旧检查只比较存储名，导致首次导入又建一个带标记的「默认」。现在无名本地分组也算单节点容器（导入时补 flag），节点页会清理多余的空容器，保留有节点的那个。
* **网络工具箱说应用的语言。** Bettbox 卡片标题此前直接渲染英文 key；现在走翻译表，测速 / 连通性测试 / 流量统计 / 节点测试替换英文（两个设置卡同样）。
* **工具设置页使用 Prism 表单，而不是裸列表。** 裸 sheet 仍预留 compact bar 的高度，形成首个分组上方的大片空白；现在每个工具的设置都以带标题的表单 sheet 打开，带标准关闭按钮，流量设置同样。
* **节点编辑不再提供 Multiplex。** 段落及派生状态已移除（节点 JSON 里已有的 `multiplex` 对象保存时原样保留）；TLS fragment 行现在是开关，而不是文本框。
* **代理页接管「清除测试结果」。** 配置卡长按菜单移除该项，以及「清除流量统计」和「分组设置」；代理页右上角菜单可清除当前配置的测试结果。
* **订阅卡片显示剩余量。** 配额行显示 `剩余 87.7 GB · 到期 Nov 30, 2026`；无到期日显示「永久」，无总量显示「剩余 无限」；本地配置仍不显示配额行。
* **未命名订阅会自己取名。** 订阅名称不再必填：新订阅取服务端 `Profile-Title`，其次 URL 主机（去掉 `www.`）；已有订阅清空名称后回退到 URL 主机。

**调整**

* **连通性卡片改为服务状态卡片。** 头部带结论徽章（「全部可用」/「N 项异常」）与刷新按钮，下方是两列网格，最多四个固定服务；每个格子显示服务图标、名称与最近结果（延迟、部分可用/已标记、未解锁或失败）。点击仍进入完整页面。
* **网络工具箱是 Bettbox 风格卡片网格。** 单列设置列表改为 92dp 卡片网格，宽卡/高卡、图标盒与水印、按压着色，每个工具的设置放在 sheet 里；背后的开关、流量存储与出口检测不变。
* **自有代码统一一套词汇。** Dart 展示/文档/控制器层按 UI 名称称呼两个概念：配置卡 = `Configuration`，节点 = `Node`；Kotlin 源码使用 Flrone 品牌（`Bbox*`/`ThroneBoxBridge` 文件与类改为 `Flrone*`/`FlronePlatformBridge`，`bboxmodel` → `flronemodel`）。兼容边界保持不变：`profiles.json`、`profiles.platform` op、所有 wire/设置键、FFI `throne_*` 与 Android 包名。`docs/naming.md` 记录词汇与边界。
* **关于页的版本号与许可证徽章就是入口。** 点版本号检查更新，点 GPL-3.0 打开许可页；原来的「检查更新」按钮与「开源许可」行删除。致谢写明 B-box 提供早期迁移思路、Bettbox 提供细节功能参考。
* **内核链接指向维护中的 fork。** 关于页 Core 行与三份 README 都指向 `yuedaochangmendian/sing-box-ext`（Throneproj 基座 + VLESS Encryption/XHTTP/mKCP/REALITY），致谢保留上游 sing-box。

**新功能**

* **流量统计，复刻整条链路。** 工具页新增页面：总量取核心累计值，归因由宿主侧轮询器完成——每 5 秒读取连接列表，按连接的增量拆分代理/直连，并归到目标域名、节点、规则与应用，App 侧合并进按天账本（小时桶、按配置、有上限的分类映射）。页面按参考布局：启用开关（默认关闭）、今日/本周/本月 + 前后翻页、总量环 + 上传/下载 + 代理/直连、规则命中、域名/节点排行（带网站图标）、设置面板（记录明细、网站图标、7/30/90 天保留、清除数据）。核心重启时重新取基线、不记负值；账本每 5 分钟与切后台时落盘。

#### 4.15.0

FlClash 0.9.4 / 0.9.5 同步轮，只取 Throne 内核真正能回答的部分：连接列表能看出是哪个应用发起，仪表盘新增连接卡片与「有更新」提示，规则集维护状态可见。mihomo 专属能力（MITM、DNS 查询流、代理/规则 Provider、图标集、脚本）不引入。

**新功能**

* **连接按应用展示。** 每行显示发起连接的应用——图标与名称由进程路径解析（路径 → 包名，按不同路径各缓存一次，图标字节与访问控制页共用）——点应用名按该包筛选列表。行首同时把协议作为可筛选标签，活动/已关闭/全部菜单显示当前搜索下各选项的条数。
* **连接详情分组。** 原先平铺的键值页改为「概览 / 路由 / 进程 / 流量」四组；复制仍导出全部行。
* **仪表盘连接卡片。** 编辑器新增「连接」卡片（默认隐藏），显示核心状态里的实时活动连接数，本次会话采样过连接时再显示已关闭数；点击进入连接页。
* **更新提示。** 开启自动检查后，仪表盘每天检查一次（结果缓存 24 小时；失败不消耗当天次数），有新版时显示可关闭的提示，点开与「关于」页相同的更新对话框。
* **规则集状态。** 路由设置页显示启动后自动更新规则集的结果——数量、失败项与时间——不再只写进日志。
* **搜索自动聚焦。** 打开顶栏搜索会先让页面输入框失焦，再把焦点与键盘交给搜索框；分段控件遵循系统「减少动态效果」；仪表盘出口卡片标题改为「Outbound」以留出按钮空间。

#### 4.14.1

4.14.0 正式版之后的收尾：审查证实无实现的 B-box 页面已删除，审查轮的修复也已落地。

**移除**

* **只属于 B-box 的页面被删除，而不是隐藏。** 请求抓取、终端、远程会话、crash/oom/power 报告、tailscale/openvpn/openconnect/usbip 端点与 taildrop，是工具页里 Throne 从来不答的那一半——每个都被 `Capabilities.kt` 关掉，且即使强开，所有调用也会落到桥接层的 `unsupported: This screen is not wired to Throne yet`。现在页面、它们的 `box_api` 扩展、背后的控制器状态（`toolState`/`inbox`/`ping`/`transfers`/`usbDevices`/`terminal`）、能力键及其审计凭证一并删除，工具页只列宿主真正回答的入口（连接、日志、连通性测试、各设置页与关于）。审计还顺带抓到一个真缺陷：两个测试超时在界面上允许填 `0`，而宿主只存正值。

**修复**

* **一次覆盖宿主、传输与界面的审查修复。** `data.roomSql` 现在拒绝应用私有存储之外的路径（`BboxRoomSnapshot.confinedFile`）；权威文档在原子改名之前会 fsync（断电可能让 `profiles.json` 变成空文件，而迁移门禁见到文件存在就跳过重新导入）；Action id 改为单调计数器 + 每引擎 nonce（同一微秒内的两次调用会让第一个一直挂到超时）；WebDAV 下载在流式接收时就设上限（整份容器在任何解码器运行前就被整体缓冲）；服务端侧的动作超时现在报 `unanswered` 而不是 `failed`。「需要重启 → 应用」现在真的会重启——宿主的 `app.restart` 会停服务并重新拉起，而旧的 `restart: true` 参数被直接丢弃，导致 `AppRestart` 级设置（日志缓冲）永远无法生效——失败时按钮也会提示。清除安卓日志会先确认；规则编辑器的枚举标签已翻译；快捷设置磁贴把读取配置的操作挪出主线程；旧 WebDAV 密码不再被镜像进 Room（升级时的一次性 fold 仍会读旧行）。`channel_audit` 现在也会对「凭证文件已被删除」的 `DYNAMIC_SITES` 条目报失败，上一轮清理后的 taildrop 条目正是这样漏过去的。

**性能**

* **WebDAV 备份的哈希重新变回线性——几个热列表也不再反复自我复制。** 备份索引用的 SHA-256 每处理一块就用 `removeRange(0, 64)` 排空缓冲，会把剩余元素整体前移：复杂度与容器大小成平方，几 MB 的备份就能让 isolate 卡上数分钟。现在整块直接从输入按偏移读取（两次 update 之间只保留不足一块的尾巴，1 MiB 的 FIPS 向量与奇数分块测试覆盖了它）。同一批修改还有：WebDAV 响应体改用 `BytesBuilder` 累积，不再用可增长列表（256 MiB 上限的判断变成每块 O(1)）；日志窗口改为单遍合并，不再每个事件复制最多 512 行约 5 次；每个设置控件只监听自己的键，而不是整张设置表；应用图标按 `package@lastUpdateTime` 缓存，重开访问控制页不再逐个重新解析与压缩图标。

**调整**

* **首页内存卡片改为 FlClash 式：标题「内存信息」，占用条只分应用与内核两段，两项相加等于进程总量。** 内核的 native 分配计为内核份额，进程其余部分计为应用；ART 堆与其他 PSS 的原始数值仍在详情页以行项目列出（「其他」移到「应用」分组）。详情页摘要与卡片使用同一拆分。

#### 4.14.0

这一条线做了四类事：配置/代理两页的职责终于分清，启动按钮由来已久的冻结在根因上解决，日志页合并成单一时间流并新增 `silent` 级别，传输层也不再在画帧线程上付出与载荷成正比的开销。

**新增**

* **访问控制新增「智能选择」。** 一键按 Bettbox 的「智能选择」填好分应用清单：模式「仅代理选中应用」时选中所有**非**国内应用，模式「绕过选中应用」时正好相反。分类器（`ChinaApps`）移植自 Bettbox 的规则——先是一张海外发行商跳过表（名字本来会命中下面规则的），再是国内发行商/应用前缀表（按点边界匹配，`com.miui` 不会误吞 `com.microsoft…`），最后是每次安装一次、带缓存的包管理器查询，用来补名字给不出的两个信号：声明的组件类名（内嵌国内 SDK 的套壳应用）与签名证书国家（`C=CN`/`C=86`）。它只写草稿，仍然由保存提交；规则里「名字」那一半有单测。
* **日志页合并为一条时间流。** 来源切换（全部/内核/安卓/上次会话）与每行的等级徽章（同时兼作显示筛选）都删掉了：两条尾按时间合并渲染，每行保持写入时的原样，只留搜索、导出、滚离暂停和记录级别。上次会话的归档不再拉取。
* **记录级别新增 `silent`。** 它是客户端级别：选中后把 `logLevel` 写成 `panic`（内核接受的最安静值）、让 logcat 走 `*:S`，并丢弃本进程自己要过滤的内核行——什么都不记录，又不往配置里塞内核不认识的值。标签从已存的 logcat 级别读回，重启后仍显示。
* **配置页有两种模式：配置与单节点。** 一个按钮在配置列表（订阅与本地配置）与单节点列表之间切换，并连带切换当前配置：进入节点页会把单节点容器设为当前（正在运行的隧道会跟随），返回时恢复用户原先所在的订阅，节点列表每次切换都重新加载。单节点有自己的容器分组，配置网格里看不到——手贴的链接永远不会变成一张配置卡；当它是当前配置时，代理页直接绘制该容器的节点（没有分组页签或页头）。节点页列出每个节点的类型与最近延迟，可选中、打开对应类型表单、复制分享链接、删除。导入走配置编辑器同一套 `ProfileImport`：单条链接直接打开该节点的编辑器，多行列表（含 base64 订阅）逐行加入，导入器的拒绝原因会如实报出而不是整贴失败；工具栏的「新建节点」菜单保留按协议填写表单的流程。桥接层在既有节点 CRUD 之上新增两个职责（`nodeList`、`nodeParse`）；一个组件测试钉住模式/配置切换、隐藏容器与列表，一个 JVM 测试钉住 `single` 线上标志。
* **单节点导入进入节点列表，而不是变成配置。** 以前保存一条粘贴的链接会额外生成一张「Default」分组的配置卡。现在单节点进入自己的容器分组：节点页（第二种模式）显示它们，配置网格不显示，宿主也不会因为一次节点导入而顺手建组。节点页列表、剪贴板导入与按协议填表共用同一个容器，所以「我的节点去哪了」只有一个答案。
* **代理页是配置页的另一半。** 它此前从选择推导分组，导致只有当前配置的那个分组有一个页签，其他配置在代理页完全不可见。现在每个配置一个页签、顺序与配置列表一致，配置选择变化时会跟随（手动点的页签不会被撤销），并保留单节点容器的直连节点模式：选中该容器成员时页面直接渲染其节点，不显示页签。
* **长按网速卡查看诊断。** 面板会报告 FFI 驱动是否生效、内核连接状态、状态/速率事件的次数与距今时间、当前速率表、以及最后一次仪表盘总量——不用看 logcat 就能分清「数据源停了」还是「计数器停了」。

**性能与内核**

* **批量事件改为整包编码载荷，并在画帧线程之外解码。** 日志两条尾与连接列表是唯一「尺寸随载荷变化」的事件，以前以 map 列表到达：在 UI isolate 上解码，而且 `emit` 是在 codec 编码完*之后*才 post 到平台线程，编码本身也压在那里。现在宿主在生产者线程把整包编码成一条 `StandardMessageCodec` 消息（`BulkWire`），UI 在 50 KiB 以下就地解码、以上交给后台 isolate（FlClash 的 `coreIsolateDecodeBytes`）；isolate 的包装是顶层函数，闭包不会把 controller 的作用域拖进消息里（那次 offload 教训，现在由调用的形状强制）。三条流还各有一个共享的 applier，取代三段内联 `case`；顺手删掉了随日志重写一起失效的 `logs.previous` 包装。
* **内核日志按字节跨 isolate，而且只在有页面观看时推送。** 启动那波爆发现在是每批一个编码字符串（`receivedAt`、等级、正文按换行连接），而不是每行一个 map——一次拷贝取代几百次；没有日志页面打开时 worker 只维护一个有界环形缓存、什么都不发，打开页面时整段回放。UI 单趟解码该载荷。
* **点节点就地切换运行中内核的 selector。** 分组本来就是 selector 出站，所以 `groups.select` 现在先试 clash-api 的 `PUT /proxies/{group}`（组名先精确匹配标签，再接受唯一的 `/<组名>` 后缀；成员用该组自己的 `all` 列表校验），只有在无法证明成功时才回落为重建配置——API 关闭、找不到分组、内核已停止。选择无论走哪条路都会持久化，下一次启动照此生效；内核日志会记录实际走了哪条（`select: live switch …` / 回落的 reload）。
* **启动按钮残留的冻结，根因是内核在 UI 线程上启动。** Flutter 的 Android embedder 默认把平台线程与 UI 线程合并（`merged_platform_ui_thread` 默认开启），平台通道也只在平台线程上应答，于是服务引擎的 Dart isolate 把每一次同步的 `ThroneCore.create`/`start` 都跑在了画帧的那条线程上：日志里一次 303 ms 的 `ui stall` 正好夹住 `core started in 365 ms`，而慢事件、帧工作量、IPC 延迟三者都为空——忙的正是发送方，所以没有在途消息可迟到。现在服务引擎的根 isolate 只保留通道，内核（`KernelService`、FFI 驱动与面向 UI 的 IPC 端口）搬进 spawned isolate 的独立 VM 线程；内核仍留在自己的 isolate group 与堆里，独立引擎带来的 GC 隔离不变。一个单测端到端驱动 `serviceMain`：根通道、worker spawn、host 调用代理与 IPC hello。
* **Prism UI 同步到上游 0.1.3。** 内置版本停在 `260f53f1e`，其后十三个提交里已有七个；剩下四个文件按包名改写导入后取入：排版强调、行尾长值修复、菜单标签宽度、可折叠区块的标题说明/前置间距。带本地补丁的文件未动，manifest 哈希与来源说明同步更新。
* **仪表盘按真实变化重建，而不是每个流量 tick 都重建。** 页面与出站模式卡改为监听一个只含原始值的布局记录，而不是每秒被替换的仪表盘 map；重启提示在第二次配置变化时重新计时；速度卡片在没有样本时显示 `--`。

**修复**

* **连接页不再把一条连接的累计流量当成每秒速率。** clash-api 给每条连接的是**累计** `upload`/`download`（mihomo 的形状），而宿主把它们直接塞进线上表示速率的那两个字段，于是每一行都读成 `1.2 MB · 1.2 MB/s`：第二个数字就是第一个。现在两者分开采样——线上的 `upload`/`download` 是对上一次 1.5 s 采样的差分，`uploadTotal`/`downloadTotal` 保留累计值——并且内核不再上报的连接会保留下来并打上 `closedAt`（有界环形缓存，关掉页面也不丢），所以「活动/已关闭/全部」筛选与「已关闭」标签才名副其实，而不是「已关闭」永远为空。
* **窗口失焦时速度卡仍在更新。** 生命周期门控曾把 `inactive`（可见但没有窗口焦点：分屏、通知栏、系统对话框）当作后台，于是流量重建被挂起，另一个窗口一获得焦点卡片就冻住。现在只有应用真的隐藏（`paused`/`hidden`/`detached`）才挂起，与 FlClash 的实时仪表盘一致，并有单测钉住该判断。
* **内核就绪状态只有一个答案。** 驱动此前用四个互相独立的标志（启动中、停止中、恢复中、实例丢失）描述自己，状态文字、启动守卫与诊断面板各自组合它们。`KernelPhase`——idle / starting / running / stopping / lost / recovering——在一处推导，显示在速度卡长按面板里，并由测试钉住 idle → starting → running → idle 与 lost → recovering → running 两条路径。`starting` 与 `stopping` 现在是一个值而不是一对，因此不可能互相矛盾。
* **启动路径说清「在等什么」，并且不再把「没有应答」与「被拒绝」混为一谈。** 服务引擎的启动自成一个阶段（`KernelPhase.engineStarting`），而不是一段匿名的「未连接」窗口；宿主会报告这次启动是新建了引擎还是接入了一个预热好的引擎——此前预热先完成会让这次点击丢掉启动命令，因为宿主是在创建之前采样的「是否在运行」。内核始终没有应答的启动保持按钮的乐观态（由心跳恢复收敛）；明确的拒绝仍然回滚。运行时长一格读取内核自己的计时，所以时钟跳变既不会让它跳也不会让它变成负数。
* **速度卡不再显示假的 0 B/s。** 速率事件此前被内核的 `trafficAvailable` 标志门控；一个从未设置该标志的快照（旧内核构建，或与 box 竞争的读取）会压掉所有样本，于是隧道明明在跑流量，卡片整场都读 0。现在速率由累计的 `uplinkTotal`/`downlinkTotal` 除以实际耗时推导（每次调用的增量可能被任何其他 `Status()` 读取者吃掉），带速率键的快照总是发布；空闲隧道仍读真实的 0，卡片在第一个样本到来前显示 `--`。单测同时钉住「不依赖该标志的采样」与「由总量推导的速率」。
* **其他修复：** 更新间隔对话框在退出动画后释放控制器；连通性卡片改成读可注入的 provider；死掉的通道分支清除（`apps.rescan`、`apps.permission`、`serviceStatus` 能力、`BboxBridge.isRunning`）。
* **反复启停不再冻结启动按钮。** 当一次生命周期操作抛错或永不返回时，`StatusPanel._toggle` 会把 `_busy` 标志留在原地，于是卡片的开关在本次会话余下时间里一直禁用。现在该调用跑在 `try/finally` 里并带 20 s 超时、失败会上报。开关本身对齐 FlClash 的启动按钮：600 ms 的保持窗口吸收连点，播放/暂停/网络/连接中的图标交叉淡入并缩放而不是硬切，连接中用一个转圈替代图标，形状变形改用 `easeInOutCubic` 而不是会过冲的曲线。

**移除**

* **路由测试已移除。** Tools 入口、页面、`ActionMethod.routeTest`、`box_api` 包装与 Go 处理程序（`core/mobile/route_test_actions.go`）全部删除；pin 住的内核里 `Instance.TestRoute` 原样保留但无调用方，action 契约审计重新计为 22 个请求。
