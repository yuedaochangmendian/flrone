package io.flrone.bridge

/**
 * The last-resort start a tile / boot / always-on VPN can perform when the UI
 * engine is not up but has already chosen native kernel ownership (W5b2).
 *
 * There is no Dart isolate to build a config on that path. The only safe
 * source is the A15 accepted-config record: a config the UI already built and
 * the core already accepted, still stamped with the fingerprint of the inputs
 * it was built from. A record whose fingerprint no longer matches is stale —
 * rebuilding it would need the UI — so the caller must fail closed instead of
 * starting a service engine behind the UI's back.
 *
 * Kept as a pure decision over the stored map so the accept/reject rules are
 * JVM-testable without Android preferences, a Flutter engine or libcore.
 */
object NativeTileStart {

    /** The three facts a native start needs, all taken from one accepted record. */
    data class Accepted(
        val coreConfig: String,
        val identity: String,
        val involvedProfileIds: List<Long>,
        /**
         * True when the config was built with the user's "start without waiting
         * for rule-sets" consent. The deferred sets start empty and need the
         * native retry ([NativeRuleSetUpdate.schedule]) because no Dart kernel
         * worker exists on this path to run the usual 15/60/300 s loop.
         */
        val deferRuleSets: Boolean = false,
    )

    /**
     * Reads the record through [AppliedConfigStore] and returns it only when
     * its fingerprint still matches the current inputs. [fingerprint] is
     * sampled by the caller *before* any start work, the same rule the Dart
     * applied-config record uses; [readFingerprint] / [readOptions] are seams
     * for a JVM test.
     */
    fun fromStore(
        fingerprint: String,
        readFingerprint: () -> String? = { AppliedConfigStore.appliedFingerprint() },
        readOptions: () -> Map<String, Any?>? = { AppliedConfigStore.appliedOptions() },
    ): Accepted? {
        val stored = readFingerprint() ?: return null
        if (stored.isEmpty() || stored != fingerprint) return null
        return from(stored, readOptions() ?: return null)
    }

    /**
     * The cheap decision the service uses before choosing the native path for
     * an automatic (tile/boot/always-on) start: is there an accepted config
     * whose fingerprint still matches? A false answer falls back to the
     * service engine; true means native ownership is viable without a UI.
     */
    fun hasCurrent(
        fingerprint: String,
        readFingerprint: () -> String? = { AppliedConfigStore.appliedFingerprint() },
        readOptions: () -> Map<String, Any?>? = { AppliedConfigStore.appliedOptions() },
    ): Boolean = fromStore(fingerprint, readFingerprint, readOptions) != null

    /**
     * Pure validation of one stored options map. [identity] is the accepted
     * fingerprint — the same identity `KernelService._startIdentity` derives
     * when a fingerprint is available, so a later UI engine's snapshot check
     * sees the same key.
     */
    fun from(identity: String, options: Map<String, Any?>): Accepted? {
        if (identity.isEmpty()) return null
        val coreConfig = options["coreConfig"] as? String ?: return null
        if (coreConfig.isEmpty()) return null
        val ids = (options["involvedProfileIds"] as? List<*>)?.mapNotNull { value ->
            when (value) {
                is Number -> value.toLong()
                is String -> value.toLongOrNull()
                else -> null
            }
        }.orEmpty()
        return Accepted(
            coreConfig = coreConfig,
            identity = identity,
            involvedProfileIds = ids,
            deferRuleSets = options["deferRuleSets"] == true,
        )
    }
}
