package io.nekohasekai.sagernet.database

import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.route.RuleSetCatalog
import java.io.File
import java.io.IOException

/**
 * The bundled rule-set catalog: `srslist.h`, generated from appshubcc/bett-rules by
 * `tools/local-build/gen_srslist.py` and packaged under `assets/routeprofiles/`.
 *
 * The pure-Dart picker and the Go config builder read the runtime copy at
 * `filesDir/routeprofiles/srslist.h`; [ensureCatalog] materializes it, replacing a
 * previous release's catalog when the APK's bundled one changes.
 */
object RouteRepo {
    const val SRS_LIST = "srslist.h"
    private const val DIR = "routeprofiles"

    private val cacheDir: File get() = File(app.filesDir, DIR)

    internal fun srsListFile(): File = File(cacheDir, SRS_LIST)

    /** A bundled asset (`assets/routeprofiles/<path>`), null when the build has none. */
    internal fun readAsset(path: String): String? = try {
        app.assets.open("$DIR/$path").bufferedReader().use { it.readText() }
    } catch (e: IOException) {
        null
    }

    /**
     * The bundled routing-table presets (the JSON files under
     * `assets/routeprofiles/profile`),
     * each as its file name and raw JSON text. The preset carries only native
     * kernel rules; the Go side derives a provider per referenced tag through the
     * same catalog the default table uses, so the mirror choice still applies and
     * no URL is baked into the asset.
     */
    fun presets(): List<Pair<String, String>> = try {
        app.assets.list("$DIR/profile").orEmpty().sorted().mapNotNull { name ->
            if (!name.endsWith(".json")) return@mapNotNull null
            readAsset("profile/$name")?.let { name.removeSuffix(".json") to it }
        }
    } catch (e: IOException) {
        emptyList()
    }

    /**
     * Makes the APK's bundled catalog authoritative at [srsListFile].
     *
     * The pure-Dart rule-set picker reads only the runtime copy (ADR 0005 phase 3),
     * and the Go config builder reads the same file. A fresh install has no file; an
     * app update has the previous release's file and must not keep resolving its old
     * URLs forever. [RuleSetCatalog.seedIfChanged] writes the bundled catalog in both
     * cases and leaves an identical file alone.
     *
     * Returns whether the file was written.
     */
    fun ensureCatalog(): Boolean = try {
        val written = RuleSetCatalog.seedIfChanged(srsListFile(), readAsset(SRS_LIST))
        if (written) RouteManager.invalidateCatalog()
        written
    } catch (e: Exception) {
        Logs.w("routeprofiles: cannot seed $SRS_LIST", e)
        false
    }
}
