# Bettbox 后台留存与网络策略分析

## 更正：上一版认错了项目

本文上一版分析的是 `E:/hu/Temp/bbox/B-box-main`，包名 **`io.nekohasekai.sfa`**、
版本 1.14.2——那是 **SFA（sing-box for Android）**，Compose UI，**不是 Bettbox**。

真正的 Bettbox 在 `E:/hu/Temp/bettbox-1203`（**1.20.3**）与
`E:/hu/Temp/bettbox/Bettbox-main`（**1.20.4**），包名 **`com.appshub.bettbox`**，Flutter UI。
Flrone 注释里的「B-box」「Bettbox」指的都是后者。

由此，上一版断言「`SuspendModule` / `dozeSuspend` / `closeIdleOutbounds` 在 Bettbox 中不存在、
Flrone 注释需更正」——**该断言错误，现予撤回**。三个符号在真 Bettbox 中全部存在：

| 符号 | 位置 |
| --- | --- |
| `SuspendModule` | `android/.../modules/SuspendModule.kt:14` |
| `Core.dozeSuspend` | `android/.../core/Core.kt:135` |
| `closeIdleOutbounds` | `core/suspend.go:122`（聚合）→ `closeIdleOutbound:154`（单个） |

**Flrone `performance_actions.go` 的那条注释是准确的。**

下文行号均指 `bettbox-1203`。

## 一、Doze 策略：Flrone 是忠实移植

`modules/SuspendModule.kt`：

```kotlin
shouldSuspend = !isScreenOn && isDeviceIdleMode      // :33
updateSuspendState(): postDelayed(suspendRunnable, 3000L)  // :47
resume(): Core.dozeSuspend(false); VpnPlugin.onUpdateNetwork()  // :38-40
receiver: SCREEN_ON / USER_PRESENT → resume()        // :56-57
install filter: SCREEN_ON/OFF, USER_PRESENT, DEVICE_IDLE_MODE_CHANGED  // :71-78
```

与 Flrone `DozeModule` 逐项对照：

| 项 | Bettbox | Flrone |
| --- | --- | --- |
| 暂停条件 | 息屏 **且** device idle | `DozePolicy.shouldDoze` 同 |
| 进入防抖 | 3000 ms | `ENTER_DELAY_MS = 3_000L` |
| 立即唤醒 | SCREEN_ON / USER_PRESENT | 同 |
| 唤醒后刷新 | `onUpdateNetwork()` | `Wake()` + `ResetNetwork()` |

### 唯一的实质差异：刷新强度

Bettbox 的 `VpnPlugin.onUpdateNetwork()`（`plugins/VpnPlugin.kt:265-270`）：

```kotlin
val dns = getCurrentDns()
if (dns == lastDns) return      // 未变化直接返回
lastDns = dns
Core.setDns(dns)
```

**只是「DNS 变了才重设 DNS」**，不是全量网络重置。Flrone 的唤醒分支做的是
`Instance.ResetNetwork()`（等价 Clash `connectionsCloseAll` 的网络半部）。
这是**有意做得更强**：doze 期间 OS 可能轮换默认网络、改 DNS、回收 socket，
仅比对 DNS 不足以覆盖接口索引变化。

内核侧的挂起/恢复（`core/hub.go`）另有分工：

| 模式 | 动作 | 行 |
| --- | --- | --- |
| 1 = 完全挂起 | `tunnel.OnSuspend()`、暂停健康检查与 WireGuard、关统计追踪、`resetOverlays`、`closeIdleOutbounds`、`freeCoreMemory(true)` | 1374-1389 |
| 2 = doze 挂起 | 暂停健康检查、`closeIdleOutbounds`、`SuspendTrafficStats(true)`、`freeCoreMemory(true)` | 1395-1400 |
| 0 = 恢复 | 按前一模式恢复健康检查/WireGuard/NTP；**不在此处做网络重置** | 1402-1431 |

即：网络刷新由 Kotlin 侧的 `resume()` 配一次，内核恢复分支本身不重置。
Flrone 注释所述「pairs dozeSuspend(false) with an explicit network refresh」正指此处。

## 二、网络变化：QuickResponse

这是与 Flrone `networkChangeResetConnections` 直接对应的机制。

### 应用侧门控（`plugins/VpnPlugin.kt:406-412`）

```kotlin
fun handleQuickResponse() {
    if (GlobalState.currentRunState != RunState.START) return
    if (defaultNetworkChangedAt <= maxOf(tunStartedAt, quickResponseAt)) return
    quickResponseAt = SystemClock.elapsedRealtime()
    scope.launch { Core.onNetworkChanged() }
}
```

**时序守卫值得注意**：网络变化时间戳必须晚于「隧道启动」与「上次响应」两者，
否则不响应。这挡掉两类误触发：隧道启动前的陈旧变化、以及同一次变化的重复上报。

### 内核侧动作（`core/lib_android.go:360-368`）

```go
if !isInit || !state.CurrentState.VpnProps.QuickResponse { return }
log.Infoln("[APP] Network changed, resetting connections")
closeConnections()
closeIdleOutbounds(tunnel.Proxies(), tunnel.Providers())
resolver.ResetConnection()
```

**受用户设置 `QuickResponse` 门控**——与 Flrone 用 `networkChangeResetConnections`
门控应用层强制重置是同一设计。Bettbox 另外还关闭空闲出站并重置 resolver。

### 空闲出站关闭（`core/suspend.go:122-158`）

```go
closeIdleOutbounds(proxies, providers)  // 遍历两者，逐个 closeIdleOutbound
closeIdleOutbound(p) { if c, ok := p.Adapter().(outbound.IdleCloser); ok { c.CloseIdle() } }
```

`outbound/patch_idle.go` 为 Hysteria/Hysteria2/TUIC/Trojan/Vmess/Vless/AnyTLS 各实现
`CloseIdle()`。**Flrone 的内核没有对应接口**——这正是注释里「has no sing-box
equivalent in this core」的含义，属实。

## 三、后台留存的其余机制

| 机制 | 实现 | 出处 |
| --- | --- | --- |
| 前台服务 | `startForeground(notification, useSpecialType = !isSuspended)`——**挂起时切换前台服务类型** | `BettboxService.kt:155` |
| 智能停止时的通知 | `useSpecialType = !GlobalState.isSmartStopped` | `BettboxService.kt:199` |
| 屏幕状态 | 独立 receiver → `VpnPlugin.notifyScreenStateChanged` → `Core.screenStateChanged` + 速率 ticker 开关 | `BettboxService.kt:49-78`、`VpnPlugin.kt:272-283` |
| 电池优化 | `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` 引导 | `AppPlugin.kt:702` |
| 开机 | `BootReceiver` 只认 `ACTION_BOOT_COMPLETED` | `BootReceiver.kt:17` |
| 内存压力 | `onTrimMemory` | `BettboxService.kt:209` |

速率 ticker 与屏幕绑定：`updateSpeedTicker(isScreenOn)` 亮屏 ensure、息屏 stop
（`VpnPlugin.kt:279-285`）——**息屏只降采样开销，不停隧道**，与 doze 才挂起相呼应。

## 四、给 Flrone 的两条可借鉴项

1. **QuickResponse 的时序守卫**：`网络变化时间戳 > max(隧道启动, 上次响应)`。
   Flrone 目前用「前后网络对象不同」判定，能挡住重复上报，但挡不住
   「隧道刚启动就收到一条启动前的陈旧变化」。加一个时间戳下界成本很低。
2. **挂起时切换前台服务类型**：Bettbox 用 `useSpecialType` 在挂起/智能停止时
   改变前台服务类型，让系统在低功耗状态下对服务的归类更贴切。

## 五、结论

- Flrone `performance_actions.go:56-67` 的注释**属实，无需更正**。
- 需要更正的是**本文上一版**：它分析了 SFA 而非 Bettbox，并据此错误指控了那条注释。
- 唯一可精确化之处：Bettbox 的唤醒刷新是 **DNS 变化门控的 setDns**，
  而 Flrone 做的是全量 `ResetNetwork()`；两者不等价，Flrone 更强，这是有意的。
