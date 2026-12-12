package io.flrone.bridge

import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.database.DataStore

/**
 * The ONE writer of the platform's settings mirror of the selection.
 *
 * The authority is `profile_selection.json`: Dart writes it from the UI, and the
 * headless first-run bootstrap ([NativeConfigBuild]) is the one registered
 * exception. Platform surfaces with no document reader — the widget, the tile,
 * the notification and the foreground service — still read the two legacy
 * settings keys, so the settled selection is mirrored there.
 *
 * The mirror is derived and never read back as authority: `config.prepare`
 * resolves the profile from the document only. Before this, `config.prepare`
 * preferred the mirror, so the two stores could disagree about what the next
 * build would run, and `settings.reset` could silently resurrect an old choice.
 */
internal object SelectionMirror {

    /**
     * Writes both keys in one settings-document write (one fsync). Returns true
     * when the store changed; an already-correct mirror is left untouched so a
     * repeated start does not rewrite the document.
     */
    fun write(profileId: Long): Boolean {
        if (profileId <= 0L) return false
        if (DataStore.selectedProxy == profileId && DataStore.currentProfile == profileId) {
            return false
        }
        DataStore.configurationStore.putAllAndNotify(
            linkedMapOf(
                Key.PROFILE_ID to profileId.toString(),
                Key.PROFILE_CURRENT to profileId.toString(),
            )
        )
        // Invalidate in-flight probes even if A → B → A completes before the next catalog refresh.
        FlroneBridge.clearDisplayLatency()
        return true
    }
}
