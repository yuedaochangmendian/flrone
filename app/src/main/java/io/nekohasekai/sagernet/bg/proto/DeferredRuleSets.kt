package io.nekohasekai.sagernet.bg.proto

import io.nekohasekai.sagernet.bg.CoreRuntime
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.app
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.DeflaterOutputStream

/**
 * #65 (Android-only, the desktop has no equivalent): sing-box fetches every remote rule-set without a cached copy
 * while the router starts, and one it cannot fetch fails the whole start (route/rule/rule_set_remote.go:134-138).
 * Once the user agrees, the next start goes without waiting for them (the `deferRuleSets` field of configBuild): uncached
 * sets begin empty, and the cache file keeps them for later starts. The Dart engine owns the retry after the box is
 * up (`kernel_service.dart`); this object only keeps the consent flag and writes the empty set.
 */
object DeferredRuleSets {

    /** StartContext's E.Cause(err, "initial rule-set: ", tag). */
    private const val START_FAILURE = "initial rule-set: "

    /** How long the consent waits for the start it was given for (VPN consent, a Wi-Fi prompt); a stale one lapses. */
    private const val CONSENT_WINDOW_MS = 5 * 60_000L

    fun isStartFailure(message: String?): Boolean = message?.contains(START_FAILURE) == true

    /** The failed set's tag and the cause, from the core's start error. */
    fun describe(message: String): String = message.substringAfter(START_FAILURE)

    /**
     * Spends the consent: whether this start goes without waiting for the rule-sets.
     *
     * The desktop's consent dialog writes a timestamp; Flrone's settings screen
     * writes a plain on/off flag (`1`). Treating that flag as a timestamp put it
     * in 1970, far outside the window, so "Start without rule sets" never took
     * effect anywhere. The flag persists and is not spent; only a timestamp is.
     */
    fun consume(): Boolean {
        val at = DataStore.startWithoutRuleSets
        if (at == 0L) return false
        if (at <= 1L) return true
        DataStore.startWithoutRuleSets = 0L
        return System.currentTimeMillis() - at in 0..CONSENT_WINDOW_MS
    }

    /** The empty binary set (common/srs/binary.go Read): magic, version 1, a zlib stream holding rule count 0. */
    fun writeEmptySet() {
        val bytes = ByteArrayOutputStream().also { out ->
            out.write(byteArrayOf(0x53, 0x52, 0x53, 1))
            DeflaterOutputStream(out).use { it.write(0) }
        }.toByteArray()
        val file = File(File(app.filesDir, CoreRuntime.WORKING_DIR), CorePaths.EMPTY_RULE_SET_PATH)
        if (file.isFile && file.readBytes().contentEquals(bytes)) return
        file.parentFile?.mkdirs()
        file.writeBytes(bytes)
    }
}
