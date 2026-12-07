package io.nekohasekai.sagernet.update

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.bg.ProxyService
import io.nekohasekai.sagernet.bg.VpnService
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.USER_AGENT
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.readableMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import okhttp3.Call
import okhttp3.Request
import java.io.File
import java.io.IOException
import kotlin.coroutines.coroutineContext

/**
 * Main-process updater state shared by [UpdateActivity] and the notifications: one check or download at a time
 * (the desktop's mu_download_update), download into noBackupFilesDir/update/, verify, install.
 */
object UpdateManager {

    sealed class State {
        object Idle : State()
        object Checking : State()
        object UpToDate : State()
        class Available(val offer: UpdateChecker.Offer) : State()
        class Downloading(val offer: UpdateChecker.Offer, val done: Long, val total: Long) : State()
        class Verifying(val offer: UpdateChecker.Offer) : State()
        class Installing(val offer: UpdateChecker.Offer) : State()
        class Failed(val offer: UpdateChecker.Offer?, val message: String) : State()

        // Installing only waits for the installer's answer, which may never come; it can be dismissed.
        val busy get() = this is Checking || this is Downloading || this is Verifying
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _state = MutableStateFlow<State>(State.Idle)
    val state: StateFlow<State> get() = _state

    @Volatile
    private var job: Job? = null

    @Volatile
    private var call: Call? = null

    /** Set by [UpdateActivity] while it shows the state, so failures need no notification. */
    @Volatile
    var uiVisible = false

    /**
     * The offer of the installer session whose answer is still pending, kept apart from
     * [_state]: [dismiss] may leave `Installing` (the answer may never come), and the status
     * notification must still name the offer it belongs to.
     */
    @Volatile
    private var installingOffer: UpdateChecker.Offer? = null

    private fun updateDir(context: Context) = File(context.noBackupFilesDir, "update")

    /** The directory the Dart updater downloads into: the same one a native download uses, so
     * a cancelled system dialog can still find a file the next flow re-verifies. */
    fun updateDirectory(): File = updateDir(app)

    /**
     * Validates a downloaded APK for [installVerified]: the path arrives over the channel from
     * Dart, so it must stay inside [dir] (a traversal must not turn the installer onto another
     * file) and name a real, non-empty file. Pure file logic so a JVM test can exercise it.
     */
    fun downloadedFile(dir: File, path: String): File {
        val file = File(path)
        if (file.path.isEmpty()) throw IOException("no update file was given")
        val inside = runCatching {
            file.canonicalFile.path.startsWith(dir.canonicalFile.path + File.separator)
        }.getOrDefault(false)
        if (!inside) throw SecurityException("the update file is outside the update directory")
        if (!file.isFile || file.length() == 0L) throw IOException("the downloaded update file is missing or empty")
        return file
    }

    /**
     * S-08/SEC-2: `expected.name` comes from a remote update manifest. It must be
     * a single, plain file name before it is joined to the update directory.
     *
     * SEC-2: the reject set is defined against Dart's `UpdateDownloader._safeName`
     * (`flutter/lib/services/update_download.dart`) and compared item by item — a
     * name is accepted here only when that function would use the very same name,
     * so the host half and the Dart half cannot disagree about the file on disk:
     *
     * | `_safeName` rule           | rejected here                          |
     * |----------------------------|----------------------------------------|
     * | `replaceAll('/', ' ')`     | contains `/`                           |
     * | `replaceAll('\\', ' ')`    | contains `\`                           |
     * | `replaceAll('..', ' ')`    | contains an embedded `..`              |
     * | `.trim()` is not a no-op   | leading/trailing whitespace, blank     |
     * | `.trim()` leaves nothing   | `""`, `"."`, `".."`                    |
     *
     * `_safeName` used to rewrite those names instead of refusing them, which is
     * what made the halves disagree: a manifest name `a..b.apk` was downloaded as
     * `a b.apk` while this gate refused the offer outright. It now refuses them
     * too, so both ends reject the same names. Two conditions have no Dart
     * counterpart and stay as defence in depth: `'\u0000'` (Dart's `File` would
     * throw on it) and `File(name).name != name` (a platform-specific separator
     * or drive prefix the string tests can miss — the JVM test host reads
     * `C:x.apk` differently than Android does).
     */
    fun safeAssetName(name: String): String? {
        if (name.isBlank()) return null
        if (name != name.trim()) return null
        if (name == "." || name == "..") return null
        if (name.any { it == '/' || it == '\\' || it == '\u0000' }) return null
        if (".." in name) return null
        if (File(name).name != name) return null
        return name
    }

    /** Resolve a remote asset name under [dir], rejecting any canonical escape. */
    fun resolvedUpdateFile(dir: File, name: String): File? {
        val safe = safeAssetName(name) ?: return null
        val file = File(dir, safe)
        val inside = runCatching {
            file.canonicalFile.path.startsWith(dir.canonicalFile.path + File.separator)
        }.getOrDefault(false)
        return if (inside) file else null
    }

    /** Main-process start: leftovers of a finished or interrupted update. */
    fun onAppStart(context: Context) {
        scope.launch {
            val dir = updateDir(context)
            val now = System.currentTimeMillis()
            dir.listFiles()?.forEach { file ->
                // The Dart updater keeps `<name>.part` + `<name>.part.json` so an interrupted
                // transfer can resume in a later session; a verified APK or any other artifact
                // is still cleared. Resume state older than a week is not worth its disk usage.
                if (!keepUpdateLeftover(file.name, file.lastModified(), now)) {
                    file.deleteRecursively()
                }
            }
        }
        if (BuildConfig.IN_APP_UPDATER) UpdateScheduler.schedule(keepExisting = true)
    }

    /** Whether [onAppStart] must leave an artifact for the Dart updater to resume from. */
    internal fun keepUpdateLeftover(name: String, lastModified: Long, now: Long): Boolean {
        if (!name.endsWith(".part") && !name.endsWith(".part.json")) return false
        return now - lastModified <= UPDATE_RESUME_MAX_AGE_MS
    }

    private const val UPDATE_RESUME_MAX_AGE_MS = 7L * 24 * 60 * 60 * 1000

    @Synchronized
    fun check() {
        if (_state.value.busy || _state.value is State.Installing) return
        _state.value = State.Checking
        job = scope.launch {
            val result = UpdateChecker.check(app, withNotes = true)
            ensureActive()
            _state.value = when (result) {
                is UpdateChecker.Result.UpToDate -> State.UpToDate
                is UpdateChecker.Result.Available -> State.Available(result.offer)
                is UpdateChecker.Result.Failed -> State.Failed(null, result.message)
            }
        }
    }

    @Synchronized
    fun download(offer: UpdateChecker.Offer) {
        // `Installing` waits for the installer's answer, which owns the state and the offer
        // until onInstallStatus arrives; a second flow here would orphan it.
        if (_state.value.busy || _state.value is State.Installing || !offer.installable) return
        UpdateNotifications.cancelAvailable(app)
        _state.value = State.Downloading(offer, 0, offer.expected!!.size)
        job = scope.launch {
            try {
                val file = fetch(offer)
                _state.value = State.Verifying(offer)
                UpdateVerifier.verify(app, file, offer)
                _state.value = State.Installing(offer)
                installingOffer = offer
                if (isServiceRunning()) DataStore.resumeAfterUpdate = DataStore.selectedProxy
                UpdateNotifications.cancelProgress(app)
                UpdateInstaller.install(app, file)
            } catch (e: Exception) {
                installingOffer = null
                // cancel() aborts the HTTP call too, which surfaces as an IOException
                if (e is CancellationException || !isActive) {
                    UpdateNotifications.cancelProgress(app)
                    _state.value = State.Available(offer)
                } else {
                    Logs.w("Update failed", e)
                    fail(offer, if (e is UpdateVerifier.Rejected) e.message!! else e.readableMessage)
                }
            } finally {
                call = null
            }
        }
    }

    fun cancel() {
        job?.cancel()
        call?.cancel()
        val state = _state.value
        val next = stateAfterCancel(state)
        if (next !== state) {
            if (state is State.Installing) installingOffer = null
            _state.value = next
        }
    }

    /**
     * The state a user cancel publishes.
     *
     * A cancelled download or verify has a tail of its own: the flow's coroutine catches the
     * cancellation and restores `Available`, so its state is left to it. `Installing` is the one
     * with no tail — it only waits for the PackageInstaller's answer, which a dismissed install
     * prompt never produces. Left there, it refuses every later `check`/`download`/
     * `installVerified` as "another update is already in progress" for the life of the process.
     * Pure so a JVM test pins the table without an Application.
     */
    internal fun stateAfterCancel(state: State): State = when (state) {
        is State.Checking, is State.Installing -> State.Idle
        else -> state
    }

    /**
     * The Flutter updater's install half ([FlronePlatformBridge.updatesInstall]): the APK was
     * downloaded by Dart and re-verified with [UpdateVerifier.verify] before this runs. Arming
     * the Installing state routes the session's result (confirm dialog while the app is in the
     * foreground, cancelled/failed notifications otherwise) through [onInstallStatus] exactly
     * like a native download.
     */
    @Synchronized
    fun installVerified(offer: UpdateChecker.Offer, file: File) {
        if (_state.value.busy || _state.value is State.Installing) {
            throw IllegalStateException("another update is already in progress")
        }
        _state.value = State.Installing(offer)
        installingOffer = offer
        if (isServiceRunning()) DataStore.resumeAfterUpdate = DataStore.selectedProxy
        UpdateNotifications.cancelProgress(app)
        try {
            UpdateInstaller.install(app, file)
        } catch (e: Exception) {
            installingOffer = null
            fail(offer, e.readableMessage)
            throw e
        }
    }

    /** Leaves a finished state (offer shown, up to date, failure) once the UI is done with it. */
    fun dismiss() {
        if (!_state.value.busy) _state.value = State.Idle
    }

    private fun fail(offer: UpdateChecker.Offer?, message: String) {
        DataStore.resumeAfterUpdate = 0
        _state.value = State.Failed(offer, message)
        if (uiVisible) UpdateNotifications.cancelProgress(app) else UpdateNotifications.failed(app, message)
    }

    private suspend fun fetch(offer: UpdateChecker.Offer): File {
        val expected = offer.expected!!
        val dir = updateDir(app).apply { mkdirs() }
        // S-08: validate the remote asset name *before* any write, not only at
        // install time — the .part file used to be creatable outside `dir`.
        val target = resolvedUpdateFile(dir, expected.name)
            ?: throw IOException("invalid update asset name")
        // A verified download is reused when the user retries after cancelling the system dialog.
        if (target.length() == expected.size && UpdateVerifier.sha256(target) == expected.sha256) return target
        val part = resolvedUpdateFile(dir, expected.name + ".part")
            ?: throw IOException("invalid update asset name")
        part.delete()
        val request = Request.Builder().url(offer.apk!!.url).header("User-Agent", USER_AGENT).build()
        val httpCall = UpdateChecker.httpClient(timeoutSeconds = 60).newCall(request)
        call = httpCall
        httpCall.execute().use { response ->
            if (!response.isSuccessful) throw IOException("HTTP ${response.code}")
            val input = response.body?.byteStream() ?: throw IOException("empty response")
            part.outputStream().use { out ->
                val buffer = ByteArray(64 * 1024)
                var done = 0L
                var reported = 0L
                while (true) {
                    coroutineContext.ensureActive()
                    val n = input.read(buffer)
                    if (n < 0) break
                    out.write(buffer, 0, n)
                    done += n
                    if (done > expected.size) throw IOException(app.getString(R.string.update_error_size))
                    val now = System.currentTimeMillis()
                    if (now - reported >= 500 || done == expected.size) {
                        reported = now
                        _state.value = State.Downloading(offer, done, expected.size)
                        UpdateNotifications.progress(app, offer, done, expected.size)
                    }
                }
            }
        }
        if (!part.renameTo(target)) throw IOException("cannot rename ${part.name}")
        return target
    }

    /** [UpdateReceiver]: the PackageInstaller session result. */
    fun onInstallStatus(context: Context, intent: Intent) {
        // A dismissed Installing state (or any state overwrite) must not lose the offer the
        // installer's answer belongs to.
        val offer = (_state.value as? State.Installing)?.offer ?: installingOffer
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = (if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else intent.getParcelableExtra(Intent.EXTRA_INTENT)) ?: return
                if (isForeground()) {
                    try {
                        context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        return
                    } catch (e: Exception) {
                        Logs.w("Update: cannot open the installer", e)
                    }
                }
                UpdateNotifications.installPrompt(context, confirm)
            }

            PackageInstaller.STATUS_SUCCESS -> {
                installingOffer = null
                _state.value = State.Idle
            }

            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                installingOffer = null
                fail(offer, context.getString(R.string.update_install_cancelled))
            }

            else -> {
                installingOffer = null
                val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "status $status"
                fail(offer, context.getString(R.string.update_install_failed, message))
            }
        }
    }

    private fun isForeground(): Boolean {
        val info = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(info)
        return info.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
    }

    // The main process may not be bound to the service (update started from a notification), so ask the system.
    @Suppress("DEPRECATION")
    private fun isServiceRunning(): Boolean {
        val services = setOf(VpnService::class.java.name, ProxyService::class.java.name)
        return runCatching {
            app.getSystemService(ActivityManager::class.java).getRunningServices(Int.MAX_VALUE)
                .any { it.service.className in services && it.started }
        }.getOrDefault(false) || DataStore.serviceState.canStop
    }
}
