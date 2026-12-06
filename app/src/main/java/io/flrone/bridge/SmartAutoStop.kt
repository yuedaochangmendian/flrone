// The pure decision half of Bettbox 1.20.3's SmartAutoStop, ported to Flrone's
// seam shape. Bettbox's evaluate() reads ColdStart/GlobalState/VpnPlugin globals;
// here every fact arrives through [SmartAutoStopEnv], so the JVM tests pin the
// truth table and the future wiring only supplies facts.
//
// What it is NOT yet: nothing here starts or stops the core, registers network
// callbacks, or reads settings. The wiring (a ConnectivityManager listener, the
// rule source, the stop/resume/quick-response dispatch) lands in a later round;
// [SmartAutoStopEnv] is the seam it will implement.
package io.flrone.bridge

/**
 * The one rule source: enabled + the comma-separated network rules. Flrone has
 * no such setting today (nothing in SettingsSchema carries it), so the wiring
 * round supplies it — from a future setting row, a document, or a constant.
 */
data class SmartAutoStopConfig(
    val enabled: Boolean,
    val rules: String,
)

/**
 * The facts and actions SmartAutoStop needs. Kept as an interface, not a data
 * class, because the stop/resume/quickResponse callbacks are the wiring's
 * business (they will forward to the service bridge / kernel, not to tests).
 */
interface SmartAutoStopEnv {
    /** The current rule snapshot (enabled flag + network rules). */
    fun config(): SmartAutoStopConfig

    /** A tunnel is up and would be stopped. */
    fun isRunning(): Boolean

    /** The tunnel is currently in a smart stop (kept down by this feature). */
    fun isSmartStopped(): Boolean

    /** IPv4 interface addresses of the physical (non-VPN) networks, LAN only. */
    fun getLocalIps(): List<String>

    /** IPv4 default-route gateways of those networks. */
    fun getGateways(): List<String>

    /** False when the device has no physical network at all (airplane mode). */
    fun hasPhysicalNetwork(): Boolean

    /** Stop the tunnel. Returns whether the stop was initiated. */
    fun stop(): Boolean

    /** Resume a smart-stopped tunnel with the last options. */
    fun resume(): Boolean

    /** Tell a running core the default network changed (fast reconnect path). */
    fun quickResponse()
}

/**
 * The stateful decision: the Bettbox evaluate() with `smartStopOverride` and
 * `overrideNetwork` tracked here instead of in a global. Same semantics:
 *
 * - rules empty or disabled -> never stop, resume a smart stop;
 * - addresses present -> stop only when the rules match and no override is held;
 * - addresses empty but a physical network -> the interfaces have not resolved
 *   yet: do nothing, keep the current state;
 * - no physical network -> keep a smart stop, resume a running tunnel;
 * - an override (granted via [grantOverride] when the user starts the tunnel
 *   after a smart stop — Bettbox's `smartStopOverride`) pins the tunnel up on
 *   the network it was granted for and clears itself on a network change or
 *   when the rules disappear.
 */
class SmartAutoStop(private val env: SmartAutoStopEnv) {

    /** The network the override was granted on; null when no override is held. */
    @Volatile
    private var overrideNetwork: String? = null
    private val lock = Any()

    /**
     * Pins the tunnel up on the current network after the user starts it
     * following a smart stop. A later network change or a disabled/emptied
     * rule set drops the pin, so the rules take over again.
     */
    fun grantOverride() {
        synchronized(lock) {
            val config = env.config()
            val networks = if (config.enabled) config.rules else ""
            if (networks.isEmpty()) return
            overrideNetwork = NetworkMatcher.networkKey(env.getLocalIps())
        }
    }

    /** One evaluation tick. [defaultChanged] adds the quick-response pass. */
    fun check(defaultChanged: Boolean = false) {
        synchronized(lock) { evaluate(defaultChanged) }
    }

    private fun evaluate(defaultChanged: Boolean) {
        val config = env.config()
        val networks = if (config.enabled) config.rules else ""
        val ips = env.getLocalIps()
        val gateways = env.getGateways()
        val isSmartStopped = env.isSmartStopped()

        if (overrideNetwork != null) {
            val network = NetworkMatcher.networkKey(ips)
            if (networks.isEmpty() || overrideNetwork != network) {
                overrideNetwork = null
            }
        }

        var shouldStop = false
        if (networks.isNotEmpty()) {
            if (ips.isNotEmpty() || gateways.isNotEmpty()) {
                shouldStop = overrideNetwork == null &&
                    NetworkMatcher.shouldStop(ips, gateways, networks)
            } else {
                // Addresses are empty: either there is no physical network at all (airplane
                // mode) or one exists but its interfaces have not resolved yet. Neither case is
                // evidence that the rules stopped matching, so a smart stop is kept — leaving
                // shouldStop false here made the dispatch below read the unresolved case as
                // "resume", the opposite of this class's documented "do nothing, keep the
                // current state".
                shouldStop = isSmartStopped
            }
        }

        when {
            shouldStop && !isSmartStopped && env.isRunning() -> env.stop()
            !shouldStop && isSmartStopped -> env.resume()
            else -> if (defaultChanged) env.quickResponse()
        }
    }
}
