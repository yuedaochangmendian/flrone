package io.flrone.bridge

import org.json.JSONObject
import java.io.File

/**
 * The automatic-start gate (wave 4 of the FlClash alignment).
 *
 * A tile, boot, widget or always-on start that merely repeats the previous,
 * dies-before-the-UI launch repeats the failure too. Dart's boot guard already
 * records the launch (`flutter/lib/services/boot_guard.dart`): `evaluate()`
 * writes `{stage: starting, startedAt, …}` before any automatic work and
 * `markRunning()` rewrites it as `running` once the first frame has painted. A
 * marker still at `starting` and fresh is the evidence that the previous launch
 * died on its way up.
 *
 * The service side cannot read that record where it lives — the guard's store is the UI's
 * preferences document, and a tile/boot start holds no Flutter engine. So the UI mirrors the one
 * preference to `<filesDir>/documents/boot_guard.json` on every preferences write
 * (`FlronePlatformBridge.writePreferences`), and [shouldSkipAutoStart] reads that file — the same
 * `documents` directory the other cross-process documents live in.
 *
 * A gated start is deferred, not refused: the automatic start is held before any core starts
 * (`shouldHoldStart`), the service and its notification stay stopped, and the user starts the
 * tunnel deliberately — a UI start carries no silent flag and is never gated.
 *
 * The automatic starts are the ones nobody tapped: the app's own quiet start (`quick`/`boot`, which
 * carries those args) and the platform's always-on VPN start, which carries no engine args at all
 * and is recognised by its intent action instead ([isPlatformAlwaysOnStart]).
 *
 * One deliberate imprecision: while a live UI is between `evaluate()` and `markRunning()`, its own
 * marker also reads as `starting`, so a tile tap in those first frames is deferred as well. That
 * is the conservative direction (nothing starts that the user did not just ask the UI for), and
 * the freshness window keeps it to the launch itself.
 *
 * Pure JVM (only `org.json` and `java.io`): `BootGateTest` drives it with a temp file.
 */
object BootGate {

    /** The mirrored marker inside the documents directory (not a kernel-owned document). */
    const val MARKER_NAME = "boot_guard.json"

    /**
     * The preference that carries the record: Dart's `BootGuard.preferenceKey`
     * (`flutter/lib/services/boot_guard.dart`). Keep the two literals identical.
     */
    const val PREFERENCE_KEY = "bootGuardRecord"

    /**
     * The freshness window: Dart's `BootGuard.freshness` (`Duration(minutes: 10)`), the one place
     * in each language. A marker older than this is not evidence — the OS may have killed the
     * process long after it started.
     */
    const val FRESHNESS_MS = 10 * 60_000L

    /** The marker's [BootStage.starting] name, as encoded by the Dart side. */
    private const val STAGE_STARTING = "starting"

    /**
     * The marker a deliberate restart writes (`BootStage.restarting`): the launch did not die,
     * it was replaced on purpose. The automatic start is gated exactly like an interrupted
     * launch (the tunnel may still be running, so the sticky service can come back), but the
     * Dart boot guard does not treat it as a failed launch.
     */
    private const val STAGE_RESTARTING = "restarting"

    /**
     * `android.net.VpnService.SERVICE_INTERFACE`, spelled out so this object stays pure JVM (the
     * constant is a compile-time literal in `android.jar`; referencing the class would drag the
     * platform stub into a unit test).
     */
    const val PLATFORM_START_ACTION = "android.net.VpnService"

    /**
     * True when the platform started the service as an always-on VPN rather than the app starting
     * it for the user.
     *
     * Android starts an always-on VpnService with `Intent(VpnConfig.SERVICE_INTERFACE)` — the action
     * [PLATFORM_START_ACTION] and no extras (`Vpn.startAlwaysOnVpn()` in the platform's
     * connectivity service). Every start the app issues is an explicit intent pinned to the service
     * class with **no** action (`SagerNet.startChosenService`), so the action discriminates cleanly:
     * a null intent (a START_STICKY restart), a tile/boot/widget start and the user's own start all
     * answer false. The same action is how the platform *binds* the service (`VpnService.onBind`),
     * which is the existing confirmation that this is the platform's channel.
     */
    fun isPlatformAlwaysOnStart(action: String?): Boolean = action == PLATFORM_START_ACTION

    /** The marker file for an application's `filesDir`. */
    fun mirrorFile(filesDir: File): File = File(File(filesDir, "documents"), MARKER_NAME)

    /**
     * True when an automatic start must be held back: the marker says the previous launch was
     * still `starting` and is fresh enough to blame on it.
     *
     * `false` is the answer for every other shape of the world — no file, an unreadable or
     * malformed one, a stage that is not a string (or not `starting`), a `startedAt` that is not a
     * positive number, and an age outside `[0, freshnessMs]` (a marker dated in the future is a
     * clock change, not a launch). A wrong guess in that direction costs one repeated start; a
     * wrong guess the other way costs an app that cannot start by itself at all.
     */
    fun shouldSkipAutoStart(marker: File, now: Long, freshnessMs: Long = FRESHNESS_MS): Boolean {
        if (!marker.isFile) return false
        val raw = runCatching { marker.readText() }.getOrNull() ?: return false
        val record = runCatching { JSONObject(raw) }.getOrNull() ?: return false
        val stage = record.opt("stage") as? String ?: return false
        // `restarting` is a deliberate relaunch: the sticky service must not race the new UI
        // either, so it is gated exactly like an unfinished launch.
        if (stage != STAGE_STARTING && stage != STAGE_RESTARTING) return false
        val startedAt = (record.opt("startedAt") as? Number)?.toLong() ?: return false
        if (startedAt <= 0L) return false
        val age = now - startedAt
        return age in 0..freshnessMs
    }

    /**
     * Mirrors the preference value into [marker]. A [String] is written verbatim (Dart encodes the
     * record once); anything else — including the key being absent, which arrives as null — deletes
     * the file, because a mirror that disagrees with the record must never outlive the write.
     *
     * Atomic and best-effort, through the shared fsync discipline
     * ([DocumentAtomicWrite], D-01): the service may read the file at any moment, and a
     * half-written record must not look like evidence. The old direct-write fallback on a failed
     * rename is gone with the rest of the protocol. Answers whether the file is now in the
     * intended state.
     */
    fun mirror(marker: File, value: Any?): Boolean {
        if (value !is String) {
            return runCatching { !marker.exists() || marker.delete() }.getOrDefault(false)
        }
        return runCatching {
            DocumentAtomicWrite.write(marker, value)
            true
        }.getOrDefault(false)
    }

    /**
     * What kind of start this is. Every silent flag counts, including [EngineStartArgs.PREWARM]:
     * a prewarm that finished first leaves a warm engine for the later start, and the warm path
     * must not be mistaken for a user's deliberate start. A start with no flags at all is a user
     * start, unless the platform's always-on action says otherwise — or the intent was null.
     *
     * [stickyRestart] is the START_STICKY resume (T7-02): the system brought the service back
     * because the run was live, not because anybody asked for it now, so the service has to
     * rebuild the core itself and the boot guard gates it exactly like the other silent starts.
     */
    fun isAutomaticStart(
        args: List<String>,
        alwaysOnStart: Boolean,
        stickyRestart: Boolean = false,
    ): Boolean =
        stickyRestart ||
            alwaysOnStart ||
            EngineStartArgs.QUICK in args ||
            EngineStartArgs.BOOT in args ||
            EngineStartArgs.PREWARM in args

    /**
     * A blocked automatic start is held; a user start is never held, and nothing is held when
     * there is no fresh evidence of a launch that died before the UI came up.
     */
    fun shouldHoldStart(
        args: List<String>,
        alwaysOnStart: Boolean,
        bootBlocked: Boolean,
        stickyRestart: Boolean = false,
    ): Boolean =
        bootBlocked && isAutomaticStart(args, alwaysOnStart, stickyRestart)
}
