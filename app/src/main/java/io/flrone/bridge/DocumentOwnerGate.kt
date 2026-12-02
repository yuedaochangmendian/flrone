package io.flrone.bridge

/**
 * The document-owner gate for Kotlin-only write ops.
 *
 * The UI engine registers its live-owner check here when it attaches; the old
 * ServiceEngineManager registration is gone with the second engine. Fail-closed
 * by contract: until something has registered, [beforeWrite] answers `false`
 * and the caller must refuse the write — an unregistered gate means no owner,
 * never that the write may proceed unchecked.
 */
object DocumentOwnerGate {

    /** The registered owner-ensure check; defaults to refusal. */
    @Volatile
    var ensure: (suspend () -> Boolean) = { false }

    /** Runs the registered check before a document write. */
    suspend fun beforeWrite(): Boolean = ensure()
}
