// Bettbox 1.20.3 SmartAutoStop, logic half only (see modules/SmartAutoStop.kt there).
// The matcher is pure: no Android APIs, no state. Ported verbatim in behavior —
// IPv4 exact, CIDR (a bare IP means /32) and `gateway:`-prefixed rules matched
// against the default-route gateways instead of the interface addresses.
package io.flrone.bridge

/**
 * Rules are a comma-separated list: `192.168.1.10` (exact), `10.0.0.0/8` (CIDR)
 * or `gateway:192.168.1.1` / `gateway:192.168.1.0/24` (matched against gateway
 * addresses). Anything unparseable never matches; IPv6 inputs never match —
 * the address collectors already filter to IPv4.
 */
object NetworkMatcher {

    private const val GATEWAY_PREFIX = "gateway:"
    private val octetPattern = Regex("^\\d{1,3}$")
    private val prefixPattern = Regex("^\\d{1,2}$")

    /** Big-endian packed IPv4, or null for anything that is not a dotted quad. */
    internal fun parseIPv4(ip: String): Long? {
        val parts = ip.trim().split('.')
        if (parts.size != 4) return null
        var result = 0L
        for (part in parts) {
            val trimmed = part.trim()
            if (!octetPattern.matches(trimmed)) return null
            val value = trimmed.toIntOrNull() ?: return null
            if (value > 255) return null
            result = (result shl 8) or value.toLong()
        }
        return result
    }

    private fun mask(prefix: Int): Long =
        if (prefix == 0) 0L else (0xFFFFFFFFL shl (32 - prefix)) and 0xFFFFFFFFL

    /** Network address + prefix; a rule without `/` means the host itself (/32). */
    internal fun parseCIDR(cidr: String): Pair<Long, Int>? {
        val parts = cidr.trim().split('/')
        if (parts.size == 1) return parseIPv4(parts[0])?.let { it to 32 }
        if (parts.size != 2) return null
        val ip = parseIPv4(parts[0]) ?: return null
        val prefixText = parts[1].trim()
        if (!prefixPattern.matches(prefixText)) return null
        val prefix = prefixText.toIntOrNull() ?: return null
        if (prefix > 32) return null
        return (ip and mask(prefix)) to prefix
    }

    /**
     * One address against one rule. A `gateway:`-prefixed rule compares against
     * this address directly (used for gateway addresses); a plain rule compares
     * an exact IP or CIDR membership.
     */
    fun matches(ip: String, rule: String): Boolean {
        val trimmed = rule.trim()
        if (trimmed.isEmpty()) return false
        if (trimmed.startsWith(GATEWAY_PREFIX, ignoreCase = true)) {
            return matchRule(ip, trimmed.substring(GATEWAY_PREFIX.length).trim())
        }
        if (trimmed.contains('/')) {
            val value = parseIPv4(ip) ?: return false
            val (network, prefix) = parseCIDR(trimmed) ?: return false
            if (prefix == 0) return true
            return (value and mask(prefix)) == network
        }
        return matchRule(ip, trimmed)
    }

    private fun matchRule(ip: String, rule: String): Boolean {
        val trimmed = rule.trim()
        if (trimmed.isEmpty()) return false
        if (trimmed.contains('/')) {
            val value = parseIPv4(ip) ?: return false
            val (network, prefix) = parseCIDR(trimmed) ?: return false
            if (prefix == 0) return true
            return (value and mask(prefix)) == network
        }
        val value = parseIPv4(ip) ?: return false
        return value == parseIPv4(trimmed)
    }

    /** The target of a `gateway:` rule, or null when the rule is address-shaped. */
    private fun gatewayTarget(rule: String): String? {
        val trimmed = rule.trim()
        if (!trimmed.startsWith(GATEWAY_PREFIX, ignoreCase = true)) return null
        return trimmed.substring(GATEWAY_PREFIX.length).trim()
    }

    private fun matchAny(ip: String, rules: String): Boolean {
        if (ip.isEmpty() || rules.isEmpty()) return false
        return rules.split(',').any { gatewayTarget(it) == null && matches(ip, it) }
    }

    private fun matchAnyGateway(gateway: String, rules: String): Boolean {
        if (gateway.isEmpty() || rules.isEmpty()) return false
        return rules.split(',').any { rule ->
            val target = gatewayTarget(rule)
            target != null && matches(gateway, target)
        }
    }

    /** True when any interface address or gateway matches any rule. */
    fun shouldStop(ips: List<String>, gateways: List<String>, rules: String): Boolean =
        ips.any { matchAny(it, rules) } || gateways.any { matchAnyGateway(it, rules) }

    /** Stable identity of a network: the sorted, deduplicated address set. */
    fun networkKey(ips: List<String>): String = ips.toSet().sorted().joinToString(",")
}
