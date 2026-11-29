package io.flrone.bridge

/**
 * The silent-start flags the service engine's `serviceMain` entrypoint understands, named once so
 * the bridge package can shape start intents without reaching into `io.flrone.flutter`.
 *
 * They mirror Bettbox's arg semantics: `quick`/`boot` mark the app's own quiet launch, and
 * `prewarm` brings the engine up idle — its one-shot auto-start must not run.
 */
object EngineStartArgs {
    const val QUICK = "quick"
    const val BOOT = "boot"
    const val PREWARM = "prewarm"
}
