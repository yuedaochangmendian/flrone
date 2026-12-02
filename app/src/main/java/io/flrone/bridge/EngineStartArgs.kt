package io.flrone.bridge

/**
 * The silent-start flags a service start intent carries, named once so the
 * bridge package can shape start intents without reaching into the engine.
 *
 * They mirror Bettbox's arg semantics: `quick`/`boot` mark the app's own quiet
 * launch, and `prewarm` used to bring a service engine up idle (the flag stays
 * for the gate tests; no production path creates a service engine any more).
 */
object EngineStartArgs {
    const val QUICK = "quick"
    const val BOOT = "boot"
    const val PREWARM = "prewarm"
}
