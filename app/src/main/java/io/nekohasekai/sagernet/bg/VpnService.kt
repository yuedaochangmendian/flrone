package io.nekohasekai.sagernet.bg

import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.net.IpPrefix
import android.net.ProxyInfo
import android.os.Build
import android.os.ParcelFileDescriptor
import io.nekohasekai.sagernet.*
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.*
import io.nekohasekai.sagernet.utils.PlatformNotifications
import io.nekohasekai.sagernet.utils.VpnConsentPrompt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.InetAddress
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import android.net.VpnService as BaseVpnService

/** The two blocking JNI tails of a destroy run here, one at a time, not on a thread per destroy. */
private val vpnDestroyExecutor: ExecutorService by lazy {
    Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "flrone-vpn-destroy").apply { isDaemon = true }
    }
}

class VpnService : BaseVpnService(),
    BaseService.Interface {

    @Volatile
    var conn: ParcelFileDescriptor? = null

    /**
     * [conn] and the one-shot [io.flrone.core.Core.stopTun] are guarded together: a normal
     * stop reaches them through [killProcesses], an abrupt system reclaim goes straight to
     * [onDestroy], and both must converge on exactly one close + one kernel-handle drop.
     */
    private val tunLock = Any()
    private var tunReleased = false

    /**
     * The core generation whose tun THIS instance fed to the kernel. Per
     * instance on purpose (T18-2): a release must compare against the token
     * this instance published, not the process-wide cursor, or a close that
     * advanced the cursor would refuse to drop the very fd this instance
     * cached — and the next start's OpenTun would reuse that stale fd.
     */
    @Volatile
    private var tunGeneration = 0L

    /**
     * Whether this instance was the one a VPN-mode start was accepted for.
     *
     * A stray start of this class while the app runs another mode (see
     * `BaseService.Interface.stopRunner`'s ownership rule) never owned the process core, and its
     * destroy must not close the core the running service is using: CORE-02's generation gate only
     * protects a *newer* core, not the current one.
     */
    @Volatile
    private var acceptedVpnStart = false

    private var metered = false

    /**
     * Idempotent tun teardown shared by [killProcesses] and [onDestroy]. Nulling [conn] under
     * [tunLock] first is what makes a second caller a no-op: it can never close the same fd
     * twice. [tunReleased] makes `stopTun` one-shot per established descriptor as well, so
     * the kernel's cached fd is dropped only after the fd is closed, and never twice.
     *
     * [expectedGeneration] defaults to THIS instance's [tunGeneration] (T18-2):
     * the token that published the currently cached fd. A stale destroy thread
     * therefore still drops the fd it owns, while a fd a newer generation
     * published is protected by the [io.flrone.bridge.TunTokenOwner] gate.
     */
    fun releaseTun(expectedGeneration: Long = tunGeneration): Throwable? =
        synchronized(tunLock) { releaseTunLocked(expectedGeneration) }

    private fun releaseTunLocked(expectedGeneration: Long): Throwable? {
        var closeError: Throwable? = null
        val current = conn
        conn = null
        current?.let { fd ->
            runCatching { fd.close() }.onFailure { closeError = it }
        }
        if (!tunReleased) {
            tunReleased = true
            io.flrone.bridge.TunTokenOwner.release(expectedGeneration)
        }
        return closeError
    }

    /**
     * Explicit tunnel restart: drop the old descriptor *and* the kernel's cached
     * fd, so the next core start establishes a fresh VpnService with the current
     * per-app list and link properties. A plain core reload cannot do this — the
     * kernel reuses `bridgeFd` while it is positive.
     */
    fun restartTun() {
        releaseTun()
    }

    @Suppress("EXPERIMENTAL_API_USAGE")
    override suspend fun killProcesses(): Throwable? {
        // W5b2 stop ordering: the Go kernel caches the tun fd it was handed,
        // so the native core must be closed before the descriptor is released.
        // Capture the generation BEFORE closing: close bumps it, and the tun
        // token must still match the fd we are about to drop (CORE-02).
        val generation = io.flrone.bridge.NativeCoreOwner.currentGeneration()
        Logs.i(
            "VpnLifecycleTrace stage=tun-close begin " +
                "hasConnection=${conn != null}"
        )
        // CORE-17: both tails are blocking JNI crossings (the native close and
        // `Core.stopTun` through releaseTun) and the normal stop path is the
        // main looper. They run on one IO worker, in this order, so the
        // platform thread never pays either crossing.
        var cleanupError = try {
            stopNativeAndTunOnIo(
                close = { io.flrone.bridge.NativeCoreOwner.closeProcess(generation) },
                release = { releaseTun() },
                onCloseFailure = { error ->
                    Logs.w("VpnLifecycleTrace stage=native-core-close failed type=${error.javaClass.name}")
                },
            )
        } catch (error: Throwable) {
            Logs.w("VpnLifecycleTrace stage=stop-worker failed type=${error.javaClass.name}")
            error
        }
        if (cleanupError == null) {
            Logs.i("VpnLifecycleTrace stage=tun-close success")
        } else {
            Logs.w(
                "VpnLifecycleTrace stage=tun-close failed " +
                    "type=${cleanupError.javaClass.name} message=${cleanupError.message}"
            )
        }
        super.killProcesses()?.let { error ->
            if (cleanupError == null) {
                cleanupError = error
            } else if (cleanupError !== error) {
                cleanupError?.addSuppressed(error)
            }
        }
        Logs.i(
            "VpnLifecycleTrace stage=kill done hasCleanupError=${cleanupError != null}"
        )
        return cleanupError
    }

    override fun onBind(intent: Intent) = when (intent.action) {
        SERVICE_INTERFACE -> super<BaseVpnService>.onBind(intent)
        else -> super<BaseService.Interface>.onBind(intent)
    }

    override val data = BaseService.Data(this)
    override val tag = "SagerNetVpnService"
    override fun createNotification(profileName: String) =
        ServiceNotification(this, profileName, "service-vpn")

    private fun isAlwaysOnVpn(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && runCatching { isAlwaysOn }.getOrDefault(false)

    override fun onNoProfile() {
        if (isAlwaysOnVpn()) PlatformNotifications.alwaysOnNoProfile(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // The system starts an always-on VPN whatever the service mode says; the rest of the app follows the mode.
        if (DataStore.serviceMode != Key.MODE_VPN && isAlwaysOnVpn()) DataStore.serviceMode = Key.MODE_VPN
        // The consent is a pre-transition gate on the start path now (VpnPermission); this
        // branch remains the fallback for a platform-started service that has no consent yet.
        if (DataStore.serviceMode == Key.MODE_VPN) {
            if (prepare(this) != null) {
                // T7-08: only a start the app did not issue reaches here (always-on VPN, boot, a
                // sticky restart after a revoke), so there is usually no window to start the
                // consent activity from — and Android 10+ silently drops a background
                // `startActivity`. The grant is now asked for through a notification, whose tap
                // is the user gesture that makes the activity start legal; a visible UI keeps the
                // direct hop. Either way the service stops: it cannot run without the permission.
                VpnConsentPrompt.request(this, io.flrone.bridge.HeadlessMemoryRuntime.uiIsVisible)
                stopRunner()
                return Service.START_NOT_STICKY
            } else {
                // A platform start (always-on, boot) does not come through SagerNet.startService,
                // which owns the one-tunnel rule; enforcing it here too keeps a proxy-only
                // service from surviving underneath the tun. Only on the path that really starts
                // the tunnel — a stray restart in proxy mode below must not kill the proxy.
                SagerNet.stopOtherService()
                PlatformNotifications.cancelVpnConsentRequired(this)
                acceptedVpnStart = true
                return super<BaseService.Interface>.onStartCommand(intent, flags, startId)
            }
        }
        stopRunner()
        return Service.START_NOT_STICKY
    }

    inner class NullConnectionException : NullPointerException(),
        BaseService.ExpectedException {
        override fun getLocalizedMessage() = getString(R.string.reboot_required)
    }

    // The generated tun inbound is the only source of truth for the interface layout.

    /** The Builder fields one tun layout needs, fed by the FFI tun-options JSON. */
    interface TunSpec {
        val mtu: Int
        val inet4Address: List<TunPrefix>
        val inet6Address: List<TunPrefix>
        val autoRoute: Boolean
        val dnsMode: String
        val dnsServerAddress: List<String>
        val inet4RouteAddress: List<TunPrefix>
        val inet6RouteAddress: List<TunPrefix>
        val inet4RouteExcludeAddress: List<TunPrefix>
        val inet6RouteExcludeAddress: List<TunPrefix>
        val inet4RouteRange: List<TunPrefix>
        val inet6RouteRange: List<TunPrefix>
        val includePackage: List<String>
        val excludePackage: List<String>
        val httpProxyEnabled: Boolean
        val httpProxyServer: String
        val httpProxyServerPort: Int
        val httpProxyBypassDomain: List<String>
    }

    class TunPrefix(val address: String, val prefix: Int)

    /** The FFI path: the TunOptions handle crossed as JSON (Core.tunSpecJson). */
    private class JsonTunSpec(json: String) : TunSpec {
        private val o = org.json.JSONObject(json)
        private fun prefixes(key: String): List<TunPrefix> = runCatching {
            val arr = o.optJSONArray(key) ?: return@runCatching emptyList<TunPrefix>()
            (0 until arr.length()).map {
                val p = arr.getJSONObject(it)
                TunPrefix(p.optString("address"), p.optInt("prefix"))
            }
        }.getOrDefault(emptyList())

        private fun strings(key: String): List<String> = runCatching {
            val arr = o.optJSONArray(key) ?: return@runCatching emptyList<String>()
            (0 until arr.length()).map { arr.optString(it) }
        }.getOrDefault(emptyList())

        override val mtu: Int get() = o.optInt("mtu")
        override val inet4Address get() = prefixes("inet4Address")
        override val inet6Address get() = prefixes("inet6Address")
        override val autoRoute: Boolean get() = o.optBoolean("autoRoute")
        override val dnsMode: String get() = o.optString("dnsMode")
        override val dnsServerAddress get() = strings("dnsServerAddress")
        override val inet4RouteAddress get() = prefixes("inet4RouteAddress")
        override val inet6RouteAddress get() = prefixes("inet6RouteAddress")
        override val inet4RouteExcludeAddress get() = prefixes("inet4RouteExcludeAddress")
        override val inet6RouteExcludeAddress get() = prefixes("inet6RouteExcludeAddress")
        override val inet4RouteRange get() = prefixes("inet4RouteRange")
        override val inet6RouteRange get() = prefixes("inet6RouteRange")
        override val includePackage get() = strings("includePackage")
        override val excludePackage get() = strings("excludePackage")
        override val httpProxyEnabled: Boolean get() = o.optBoolean("httpProxyEnabled")
        override val httpProxyServer: String get() = o.optString("httpProxyServer")
        override val httpProxyServerPort: Int get() = o.optInt("httpProxyServerPort")
        override val httpProxyBypassDomain get() = strings("httpProxyBypassDomain").filter { it.isNotBlank() }
    }

    /**
     * The FFI route: the kernel asks for the tun through the C callback table. The fd
     * is fed back through Core.startTun with its TunInterface, so protect /
     * resolverProcess reach the kernel without any bridge.
     *
     * T7-11: the fd is only real once the kernel accepted it. A failed
     * `Core.startTun` used to be logged and the fd returned anyway, so the core
     * was told a tun it never received was live (and the descriptor leaked).
     * The fd is now discarded on refusal and -1 answered — the "no tun" answer
     * `FlroneCorePlatform.openTun` already fails the start on.
     */
    fun openTunJson(specJson: String, tun: io.flrone.core.TunInterface): Int {
        val fd = buildAndEstablish(JsonTunSpec(specJson))
        val accepted = tunFdAfterStart(
            fd = fd,
            start = { io.flrone.core.Core.startTun(fd, tun) },
            discard = ::discardEstablishedTun,
            onFailure = { failure -> Logs.w("bridge: startTun failed: ${failure.message}") },
        )
        if (accepted < 0) return accepted
        // The kernel now caches this fd. Record which core generation owns it
        // before old service instances can try to drop it (CORE-02); the token
        // is this instance's own (T18-2).
        io.flrone.bridge.TunTokenOwner.publish(tunGeneration)
        return accepted
    }

    /**
     * Drops the descriptor whose [Core.startTun] crossing failed (T7-11). The
     * kernel never cached it, so there is nothing to send `Core.stopTun` for;
     * the one-shot release gate is re-armed for the next establish instead.
     */
    private fun discardEstablishedTun() {
        synchronized(tunLock) {
            val current = conn
            conn = null
            tunReleased = true
            current?.let { descriptor ->
                runCatching { descriptor.close() }
                    .onFailure { Logs.w("bridge: tun close after startTun failure failed: ${it.message}") }
            }
        }
    }

    private fun buildAndEstablish(options: TunSpec): Int {
        if (prepare(this) != null) error("android: missing VPN permission")
        val builder = Builder()
            .setConfigureIntent(SagerNet.configureIntent(this))
            .setSession(getString(R.string.app_name))
            .setMtu(options.mtu)

        options.inet4Address.forEach { builder.addAddress(it.address, it.prefix) }
        options.inet6Address.forEach { builder.addAddress(it.address, it.prefix) }

        if (options.autoRoute) {
            if (options.dnsMode != DNS_MODE_DISABLED) {
                options.dnsServerAddress.forEach { builder.addDnsServer(it) }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                // A family gets its default route only when the tun has an address of it: without any address or
                // route of a family (and no allowFamily call) Android blocks that family, so IPv6 fails fast
                // instead of vanishing into a tun that has no IPv6 address (the core does the same below API 33).
                if (options.inet4RouteAddress.isNotEmpty()) {
                    options.inet4RouteAddress.forEach { builder.addRoute(it.address, it.prefix) }
                } else if (options.inet4Address.isNotEmpty()) {
                    builder.addRoute("0.0.0.0", 0)
                }
                if (options.inet6RouteAddress.isNotEmpty()) {
                    options.inet6RouteAddress.forEach { builder.addRoute(it.address, it.prefix) }
                } else if (options.inet6Address.isNotEmpty()) {
                    builder.addRoute("::", 0)
                }
                // Builder.check rejects a loopback prefix ("Bad address"), and loopback never enters the tun anyway.
                options.inet4RouteExcludeAddress.forEach {
                    val address = InetAddress.getByName(it.address)
                    if (!address.isLoopbackAddress) builder.excludeRoute(IpPrefix(address, it.prefix))
                }
                options.inet6RouteExcludeAddress.forEach {
                    val address = InetAddress.getByName(it.address)
                    if (!address.isLoopbackAddress) builder.excludeRoute(IpPrefix(address, it.prefix))
                }
            } else {
                // Builder.excludeRoute only exists from API 33; below that the core pre-splits
                // "everything minus the excludes" into plain ranges that replace the default routes.
                options.inet4RouteRange.forEach { builder.addRoute(it.address, it.prefix) }
                options.inet6RouteRange.forEach { builder.addRoute(it.address, it.prefix) }
            }
        }

        val includePackage = options.includePackage
        if (includePackage.isNotEmpty()) {
            val added = includePackage.count {
                try {
                    builder.addAllowedApplication(it)
                    true
                } catch (_: PackageManager.NameNotFoundException) {
                    false
                }
            }
            // None of the chosen apps is installed: an empty allow list would capture every app instead of none.
            if (added == 0) builder.addAllowedApplication(packageName)
        }
        options.excludePackage.forEach {
            try {
                builder.addDisallowedApplication(it)
            } catch (_: PackageManager.NameNotFoundException) {
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && options.httpProxyEnabled) {
            builder.setHttpProxy(
                ProxyInfo.buildDirectProxy(
                    options.httpProxyServer,
                    options.httpProxyServerPort,
                    options.httpProxyBypassDomain,
                )
            )
        }

        // Apps may then bind sockets to the underlying network themselves; FCM does this for its push channel.
        if (DataStore.allowBypass) builder.allowBypass()
        updateUnderlyingNetwork(builder)
        metered = DataStore.meteredNetwork
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(metered)
        val connection = builder.establish() ?: throw NullConnectionException()
        // Close any previous fd before overwriting to avoid leaking the old descriptor. The
        // lock shares its boundary with releaseTun, so an establish racing a destroy can never
        // leave a freshly built descriptor unclosed. A new descriptor arms stopTun again,
        // owned by the generation reserved for the start that is asking for it.
        synchronized(tunLock) {
            conn?.close()
            conn = connection
            tunReleased = false
            tunGeneration = io.flrone.bridge.NativeCoreOwner.currentGeneration()
        }
        return connection.fd
    }

    fun updateUnderlyingNetwork(builder: Builder? = null) {
        val networks = SagerNet.underlyingNetwork?.let { arrayOf(it) }
        if (builder != null) {
            if (networks != null) builder.setUnderlyingNetworks(networks)
        } else {
            // null once the network is lost: the VPN follows the system default instead of declaring a gone network.
            setUnderlyingNetworks(networks)
        }
    }

    override fun onRevoke() = stopRunner()

    override fun onDestroy() {
        // T7-03: a destroy that bypassed stopRunner still releases this
        // instance's receiver/job and — only while it still owns them — the
        // shared service slots. A newer instance's registration survives.
        teardownAfterDestroy()
        // A teardown that skipped stopRunner must still drop the notification.
        runCatching { data.notification?.destroy() }
            .onFailure { Logs.w("VpnService: notification destroy failed: ${it.message}") }
        data.notification = null
        // Close the cached-tun consumer before releasing the descriptor. Both
        // cross a blocking JNI close, so they run on one background thread;
        // onDestroy (main) must not wait. Process death is the final fallback.
        // Capture ownership on the main thread, before a possible new start
        // reserves a different generation. The core close carries that token:
        // a newer core survives the stale destroy thread (CORE-02). The tun
        // drop below uses this instance's own tun token (T18-2).
        if (!acceptedVpnStart) {
            // This instance never owned the VPN start (a stray start while the app runs another
            // mode, stopped again by onStartCommand): the tunnel and its process core belong to
            // the running service, so there is nothing of ours to close.
            super.onDestroy()
            return
        }
        val generation = io.flrone.bridge.NativeCoreOwner.currentGeneration()
        // Capture the tun token on the main thread too: by the time the worker runs, a
        // re-establish on this instance may already own a newer one (T18-2).
        val tunToken = tunGeneration
        vpnDestroyExecutor.execute {
            runCatching { io.flrone.bridge.NativeCoreOwner.closeProcess(generation) }
                .onFailure { Logs.w("VpnService: native core close failed: ${it.message}") }
            releaseTun(tunToken)
        }
        super.onDestroy()
    }
}

/**
 * CORE-17: the two blocking JNI tails of a stop, on one IO worker.
 *
 * `VpnService.killProcesses` is a suspend function called on the main looper by
 * a normal stop. The native core close and the tun release (`Core.stopTun`
 * through [VpnService.releaseTun]) both cross JNI and both may block, so they
 * run here instead of on the caller's context, in the required order: the core
 * is closed before the fd it cached is dropped.
 *
 * The close is best-effort — [VpnService]'s stop path is idempotent and the
 * shared cleanup (a second close, `super.killProcesses`) still runs — while a
 * release failure is returned for the service's cleanup-error chain.
 * Extracted so the ordering and the "not on the caller's thread" contract are
 * pinned by a JVM test.
 */
internal suspend fun stopNativeAndTunOnIo(
    close: () -> Unit,
    release: () -> Throwable?,
    onCloseFailure: (Throwable) -> Unit = {},
): Throwable? = withContext(Dispatchers.IO) {
    try {
        close()
    } catch (error: Throwable) {
        onCloseFailure(error)
    }
    release()
}

/**
 * T7-11: one tun hand-off's contract.
 *
 * [start] feeds the descriptor to the kernel; only its success makes the fd
 * real. On a refusal the descriptor is discarded and -1 is answered, so the
 * caller never reports a tun the kernel does not own. Extracted (like
 * [stopNativeAndTunOnIo]) so the failure contract is JVM-testable without a
 * VpnService or libcore.
 */
internal fun tunFdAfterStart(
    fd: Int,
    start: () -> Unit,
    discard: () -> Unit,
    onFailure: (Throwable) -> Unit = {},
): Int = try {
    start()
    fd
} catch (error: Throwable) {
    onFailure(error)
    discard()
    -1
}

private const val DNS_MODE_DISABLED = "disabled"
