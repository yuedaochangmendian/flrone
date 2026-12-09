# `instance is not running (core_-1)` 调研报告

样本：`E:/dsh/Flrone.log (2).txt`（355 行，20:47 会话）。

**注意**：随本次请求上传的 `Flrone (1).txt` 里**没有**这个错误——它是一段 20:04–20:17 的
正常会话（内核反复启动、状态 Connected）。报错在另一份 `Flrone.log (2).txt`。

## 一、结论：报错是第四层症状，首因是 C++ 运行时符号缺失

日志里的因果链，逐层都有行号：

```
dlopen failed: cannot locate symbol "_ZdlPv"            :40 :49 :105
  → io.flrone.core.Core.<clinit> 抛异常                  :280
  → 该类被永久标记初始化失败                             :276 Rejecting re-init
  → 之后每次访问 Core 都抛 NoClassDefFoundError          :29
  → setup 从未执行 → kernel base path 未设置
  → config.build 报 "kernel base path is not set"        :3 :17
  → core_-1 / instance is not running
```

`kernel base path is not set; the host must call setup first` **不是**根因，
它只是「setup 没能跑」的后果。真正的失败发生在它之前 4 秒（20:47:30 对 20:47:26 的
两次重试而言，bootstrap 失败在 :49）。

## 二、`_ZdlPv` 是什么

Itanium C++ ABI 的 mangled 名，对应 **`operator delete(void*)`**，由 libc++ 提供
（Android 上是 `libc++_shared.so`）。它不是 Go 符号，也不是 sing-box 的符号。

## 三、为什么会被引用：full flavor 链接 cronet

`buildScript/build-cshared.sh`：

```
:74  FULL_TAGS="...,with_naive_outbound,badlinkname,tfogo_checklinkname0"
:79  LITE_TAGS="with_quic,with_utls,with_clash_api,badlinkname,tfogo_checklinkname0"
:89  # cronet-go's cgo directives pass the GNU "-l:libcronet.a" form ...
:91  # The full flavor links cronet through with_naive_outbound; lite never does
```

cronet 是 **C++** 静态库。把 `libcronet.a` 链进 `libthrone.so` 后，
其中的 `operator delete` 等引用成为**未定义符号**，需在加载时由 `libc++_shared.so` 满足。

## 四、为什么没被满足：构建不打包 C++ 运行时

对 `buildScript`（`*.sh` / `*.py`）与 gradle 的**完整扫描**：
**`libc++_shared` 零命中**。NDK 里其实有这个文件：

```
E:/hu/toolchain/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/
  windows-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so
```

即：**能打包，但没有任何一步去打包它**。

## 五、已排除：pre.47（lite）不会产生这个错误

我解析了 pre.47 APK 里**每一个** `.so` 的 ELF 动态表与未定义符号：

| 库 | DT_NEEDED | C++ 相关未定义符号 |
| --- | --- | --- |
| `libcore.so` (240 KB) | libthrone, liblog, libm, libdl, libc | 仅 `__cxa_finalize` / `__cxa_atexit` |
| `libthrone.so` (54.7 MB) | libdl, liblog, libc | 仅 `__cxa_finalize` / `__cxa_atexit` |
| libapp / libflutter / 两个 jni | — | 无 |

`__cxa_finalize` 与 `__cxa_atexit` 都在 **libc** 里，不需要 libc++。
**全 APK 无 `_ZdlPv` 引用、无 libc++ 依赖。**

所以故障安装**不是 pre.47**，而是一个 **full flavor** 的包。

## 六、full 包从哪来：三处默认值不一致

| 入口 | 默认 flavor | 出处 |
| --- | --- | --- |
| `tools/local-build/local-release.sh` | **lite** | :49 |
| `buildScript/build-cshared.sh` | **full** | :24 |
| Gradle `-Pthrone.flavor` | **full** | `docs/release-flavors.md:30` |

我一直显式 `export THRONE_FLAVOR=lite` 走 release 脚本，所以产出的都是 lite。
但**任何绕过该脚本的构建**——直接 `./gradlew :app:assembleOssRelease`、
或单独跑 `build-cshared.sh`——都会得到 **full**：链 cronet、无 libc++、装载即失败。

`docs/release-flavors.md:22` 还记录过一个 **full pre.22** 的历史产物（内核 69 MB）。

## 七、本次调研的边界（不猜测）

- 我**无法在这台 Windows 主机上构建 full flavor**：cronet-go 在该平台排除文件，
  这一点先前已确认。所以「cronet 留下 `_ZdlPv` 未定义」是**从构建配置 + ELF 证据 +
  日志三方推出的机制**，不是复现出来的。
- 日志里 `.so` 的名字被脱敏成 `<key>.so`，无法从日志直接断定是 libcore 还是 libthrone；
  但栈 `Core.<clinit>` 表明是它加载的那个库。
- 我没有故障设备上的那个 APK，无法直接验它的 ELF。

## 八、建议

**立即可用**：装 lite 包（pre.47）。它的原生库已验证干净。

**真正的修法（两条，建议都做）**：

1. **full flavor 打包 `libc++_shared.so`**：在 `build-cshared.sh` 的 `build_abi` 之后，
   从 NDK sysroot 按 ABI 复制该文件到 `$DEST/$abi/`，与内核 .so 一同进入 jniLibs。
   每个目标 ABI 各一份（aarch64 / arm / x86_64 路径不同）。
2. **让默认值一致，或让缺失变响**：三处默认统一为 lite；
   或在链接了 cronet 而未 staged libc++ 时**构建期直接失败**，
   而不是产出一个装载即崩的 APK。

## 九、已实施的修复

### 1. full flavor 打包 C++ 运行时

`buildScript/build-cshared.sh`：新增 `LINKS_CRONET`（由 TAGS 是否含 `with_naive_outbound` 判定）
与 `stage_libcpp()`，在 `build_abi` 产出内核后按 ABI 从 NDK sysroot 复制
`libc++_shared.so` 到 `$DEST/$abi/`。sysroot 由已解析的 `TOOLCHAIN` 上跳一级得到，
不重复平台判断。**文件缺失即构建失败**，并直接说明「会在启动时 dlopen `_ZdlPv` 失败」。

### 2. 打包白名单放开

`core/build.gradle.kts:25` 原本是 `include("*/libthrone.so")`——**按名筛选**，
所以只 staged 还不够。已加 `include("*/libc++_shared.so")`。lite 不产出该文件，
模式自然不匹配。

### 验证

| 项 | 结果 |
| --- | --- |
| `bash -n` | 通过 |
| 隔离测试 staging：三个 ABI | 各自复制成功，大小不同（9.2M / 7.1M / 8.8M），确认按 ABI 取对 |
| lite（LINKS_CRONET=0） | 一个文件都不 staged |
| sysroot 缺失 | 按预期失败并给出诊断信息 |
| `./gradlew :core:copyNativeLibs -Pthrone.flavor=lite` | R=0，仍只 staged libcore/libthrone |

**未做**：没有改三处 flavor 默认值。打包修好后 full 可正常装载，
改默认值属于产品取舍，留给owner决定。

## 十、SELinux `avc: denied { bind }` 调研

### 机制已由代码自证

`buildScript/core-patch/core/mobile/context.go:130-133` 原文：

```
// CheckConfig never reaches a real Android platform. Returning Go's
// net.Interfaces() here makes the Go runtime bind a NETLINK_ROUTE socket,
// which SELinux denies for untrusted_app (the `avc: denied { bind }` noise).
// The check only validates the config, so an empty interface list is enough.
```

即：**`net.Interfaces()` → Go 运行时绑定 NETLINK_ROUTE → untrusted_app 被 SELinux 拒绝**。
这不是猜测，是仓库自己写下的结论，且已为 `CheckConfig` 路径规避（`NetworkInterfaces()` 返回 nil）。

### 但日志显示每次启动仍在响

说明还有别的路径在调。对构建树的完整扫描，Android 会编译到的 `net.Interfaces()` 只剩两处，
且都在 **localmods（可打补丁）**：

| 位置 | 判定 |
| --- | --- |
| `localmods/sing-tun/tun.go:254`（`CalculateInterfaceName`） | **全树无调用方**，是上游死码，排除 |
| `localmods/sing/common/control/bind_finder_default.go:27`（`DefaultInterfaceFinder.Update`） | 唯一存活候选 |

其余命中都在 `*_darwin.go` / `*_freebsd.go` / `*_portable.go`，Android 不编译。

### 与日志的对应

 denial 成对出现：`flrone-native-c`（cgo 线程）与 `Thread-NNN`（Java 线程），间隔约 12ms，
每次内核启动后重复。Java 侧确有两个 bind 点，都在每次启动时走：

- `Nets.kt:367 mkPort()` — bind 端口 0 取空闲端口（`ConfigPrepare.kt:42`，随机入站端口开启时）
- `Nets.kt:377 isLoopbackPortFree()` — bind 回环某端口探测占用（`ConfigPrepare.kt:45`）

两者都是 TCP，不是 netlink。所以 Java 侧那一条与 Go 侧那一条**可能不是同一类**。

### 本次无法确定的部分（不猜）

- 日志里 `tclass=<key>` **被脱敏**，无法读出 socket 类别。脱敏令牌 `<key>/<domain>/<ip>`
  在 Flrone 代码中不存在，是外部工具或上传前处理所致，**不是我们的日志缺陷**。
- avc 行没有栈，无法定位调用点。
- 要确定需一份未脱敏的 `adb logcat -b events | grep avc`（或 `dmesg | grep avc`），
  其中 `tclass=` 与 `scontext=` 才是判据。

### 影响评估

**未观察到功能影响**：健康日志里每次 denial 之后内核都报 `Connected`（:57 :88 :101 :118）。
被拒的是接口枚举，而 Flrone 的接口列表与默认接口监视器都由平台（Kotlin）提供，
不依赖 Go 的 netlink 枚举。所以目前它是**噪声**，不是故障。

### 建议

1. 先取一份未脱敏 avc 行确认 `tclass`。若确为 `netlink_route_socket`，
   候选就是 `DefaultInterfaceFinder.Update()`。
2. 若确认且想消除噪声：在 localmods 里让该 finder 走平台接口列表，
   与 `context.go` 已做的规避同一思路。**在确认之前不要改**——
   改错路径会真的丢掉接口信息。
3. Java 侧那两个 bind 若也被拒，需要单独看：它们决定入站端口与面板端口，
   失败会走 `mkPort()` 重选，属可恢复，但值得知道。

## 十一、原始顺带记录

健康日志 `Flrone (1).txt:58-59、98-99、106-107、120-121` 有持续的 SELinux 拒绝：

```
avc: denied { bind } for scontext=u:r:<app>:s0 ... tclass=<key> permissive=0
```

进程名 `flrone-native-c` 与 `Thread-NNN`，每次内核启动后成对出现。内核仍报 Connected，
所以它没有阻断启动；但 `bind` 被拒意味着某个 socket 操作没成，值得单独查一次。
我没有继续追它——它不是本次报错的原因。
