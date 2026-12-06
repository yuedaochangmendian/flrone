package io.nekohasekai.sagernet.utils

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.runOnIoDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

object PackageCache {

    /** UserHandle.PER_USER_RANGE (hidden API). */
    const val PER_USER_RANGE = 100000

    private const val RELOAD_DELAY_MS = 1000L

    /**
     * One complete listing. A reload builds the next one aside and publishes it whole, so readers (the core's
     * connection owner lookups on Go threads among them) never see a half-built map and never wait for a reload.
     */
    class Snapshot(
        internal val generation: Long,
        val installedPackages: Map<String, PackageInfo>,
        val installedApps: Map<String, ApplicationInfo>,
        val packageMap: Map<String, Int>,
        val uidMap: Map<Int, List<String>>,
    ) {
        private val labels = ConcurrentHashMap<String, String>()
        private val appIdMap by lazy { uidMap.mapKeys { it.key % PER_USER_RANGE } }

        /**
         * The packages of [uid]. The listing holds this user's apps only, so a uid of another user or profile (a dual
         * app, the work profile, the private space: userId * [PER_USER_RANGE] + appId) falls back to its app id.
         */
        fun packagesOf(uid: Int): List<String> = uidMap[uid] ?: appIdMap[uid % PER_USER_RANGE].orEmpty()

        fun loadLabel(packageName: String): String {
            labels[packageName]?.let { return it }
            val info = installedApps[packageName] ?: return packageName
            return info.loadLabel(app.packageManager).toString().also { labels[packageName] = it }
        }
    }

    @Volatile
    private var current: Snapshot? = null
    /** The answer a cold [snapshot] gives while [prewarm] or [awaitSnapshot] builds the real listing. */
    private val empty = Snapshot(0, emptyMap(), emptyMap(), emptyMap(), emptyMap())
    private val generations = AtomicLong()
    private val publishLock = Any()
    /** Single-flight for the first load: the caller that takes it builds the listing, the rest wait. */
    private val loaded = Mutex()
    private val registerd = AtomicBoolean(false)

    val installedPackages: Map<String, PackageInfo> get() = snapshot().installedPackages
    val installedApps: Map<String, ApplicationInfo> get() = snapshot().installedApps
    val packageMap: Map<String, Int> get() = snapshot().packageMap
    val uidMap: Map<Int, List<String>> get() = snapshot().uidMap

    /** Guards [pendingReload]: the receiver is main-thread, but register() is not. */
    private val reloadLock = Any()

    /** The coalesced reload after package broadcasts; reassigned under [reloadLock]. */
    private var pendingReload: Job? = null

    /**
     * Starts watching for package changes. The listing itself is built by start-up's [prewarm] or
     * an [awaitSnapshot] caller instead of here: the startup path only needs the receiver, and enumerating every
     * installed package (`GET_PERMISSIONS` builds a permission array per app) is a cost the
     * dashboard never looks at.
     */
    fun register() {
        if (registerd.getAndSet(true)) return
        app.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                // An update sends REMOVED (replacing) and then ADDED: the ADDED one is enough.
                if (intent.action == Intent.ACTION_PACKAGE_REMOVED &&
                    intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)
                ) return
                // A burst (store updates) costs one reload, off the main thread, once it settles.
                // register() is also reached from snapshot()/prewarm() on arbitrary threads, so
                // the coalesced slot is guarded rather than assumed main-thread-confined.
                synchronized(reloadLock) {
                    pendingReload?.cancel()
                    pendingReload = runOnIoDispatcher {
                        delay(RELOAD_DELAY_MS)
                        try {
                            reload()
                        } catch (e: Exception) {
                            Logs.w(e)
                        }
                    }
                }
            }
        }, IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REMOVED)
            addDataScheme("package")
        })
    }

    /** Returns the published listing: this one, or a newer one that a later reload already put in place. */
    @SuppressLint("InlinedApi")
    fun reload(): Snapshot {
        val generation = generations.incrementAndGet()
        val rawPackageInfo = app.packageManager.getInstalledPackages(
            PackageManager.MATCH_UNINSTALLED_PACKAGES or PackageManager.GET_PERMISSIONS
        )

        val installedPackages = rawPackageInfo.filter {
            when (it.packageName) {
                "android" -> true
                else -> it.requestedPermissions?.contains(Manifest.permission.INTERNET) == true
            }
        }.associateBy { it.packageName }

        // No GET_META_DATA: the listing feeds labels (`loadLabel`), uids and icons, and nothing
        // reads an app's meta-data bundle.
        val installed = app.packageManager.getInstalledApplications(0)
        val fresh = Snapshot(
            generation,
            installedPackages,
            installed.associateBy { it.packageName },
            installed.associate { it.packageName to it.uid },
            installed.groupBy({ it.uid }, { it.packageName }),
        )
        // Reloads run unserialized (after package broadcasts and for the app lists, both on IO), so one that queried
        // earlier must not replace a listing published by a later one.
        return synchronized(publishLock) {
            current?.takeIf { it.generation > generation } ?: fresh.also { current = it }
        }
    }

    /**
     * The published listing, or an empty one while the first load runs in the background. Never blocks: a
     * caller that needs the listing suspends in [awaitSnapshot], and the core's owner lookups use
     * [snapshotOrNull]. A cold call asks [prewarm] to build it on IO and answers empty for that one call, so
     * no caller can freeze the main thread on the package enumeration.
     */
    fun snapshot(): Snapshot = current ?: run {
        prewarm()
        empty
    }

    /**
     * The listing, building the first one off the caller's thread when there is none yet. This is the suspend
     * counterpart of the old blocking [snapshot]; a caller on the UI dispatcher waits here without holding the
     * main thread through `getInstalledPackages`/`getInstalledApplications`.
     */
    suspend fun awaitSnapshot(): Snapshot {
        current?.let { return it }
        register()
        return withContext(Dispatchers.IO) {
            loaded.withLock {
                current ?: runCatching { reload() }.getOrElse {
                    Logs.w(it)
                    empty
                }
            }
        }
    }

    /** The published listing only; callers on a Go callback thread must not wait for the first load. */
    fun snapshotOrNull(): Snapshot? = current

    operator fun get(uid: Int) = snapshot().uidMap[uid]
    operator fun get(packageName: String) = snapshot().packageMap[packageName]

    /** Warms the first listing off the main thread without making an owner lookup block. */
    fun prewarm() {
        if (current != null) return
        register()
        runOnIoDispatcher {
            if (current != null) return@runOnIoDispatcher
            loaded.withLock {
                if (current == null) runCatching { reload() }.onFailure { Logs.w(it) }
            }
        }
    }

    /** Blocking wait for the first load; UI callers must suspend in [awaitSnapshot] instead. */
    fun awaitLoadSync() {
        if (current != null) return
        register()
        runBlocking {
            loaded.withLock {
                // The first caller builds it; everyone else finds it published and returns.
                if (current == null) runCatching { reload() }.onFailure { Logs.w(it) }
            }
        }
    }

    fun loadLabel(packageName: String) = snapshot().loadLabel(packageName)

}
