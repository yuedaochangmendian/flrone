package io.flrone.bridge

/**
 * The document-owner gate, inverted so the bridge package no longer depends on
 * `io.flrone.flutter.ServiceEngineManager` to guard a document write.
 *
 * The service engine registers its bounded "bring the owner up" check in
 * [ensure] when it is installed. Fail-closed by contract: until something has
 * registered, [beforeWrite] answers `false` and the caller must refuse the
 * write — an unregistered gate means no owner can be ensured, never that the
 * write may proceed unchecked.
 */
object DocumentOwnerGate {

    /** The registered owner-ensure check; defaults to refusal. */
    @Volatile
    var ensure: (suspend () -> Boolean) = { false }

    /** Runs the registered check before a document write. */
    suspend fun beforeWrite(): Boolean = ensure()
}
