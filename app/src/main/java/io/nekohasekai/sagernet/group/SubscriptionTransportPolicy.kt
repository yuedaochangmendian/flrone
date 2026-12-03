package io.nekohasekai.sagernet.group

import java.net.InetAddress
import java.net.URI

/**
 * S-01/SEC-1: the host-side subscription edge must never put credentials or
 * device identifiers on a plaintext connection, and must never open a cleartext
 * connection to a *remote* host at all.
 *
 * Dart's `SubscriptionHttpTransport` owns the same rule for the Flutter fetcher
 * (`flutter/lib/services/transport_security.dart`: HTTPS only; plain http only
 * for a loopback/private-network literal). This object used to be the weaker
 * half of that pair: every credential-free `http://` URL was allowed through and
 * only Android's network security config
 * (`app/src/main/res/xml/network_security_config.xml`,
 * `cleartextTrafficPermitted="false"` with a single `ip-api.com` exception)
 * stopped it at the socket, so a later `domain-config` entry would have widened
 * the policy silently. That file is a *backstop*, not the rule — it does not
 * govern Dart's `HttpClient` at all, and Dart's WebDAV/subscription clients
 * enforce HTTPS at their own boundary. The gate below therefore fails closed on
 * its own, with the same host rule as Dart, and the network security config
 * keeps acting as an independent second layer.
 *
 * Loopback is not treated as secure: a `http://127.0.0.1` URL from an imported
 * document is an SSRF surface, not a trusted local service, so credentials are
 * still stripped and a URL userinfo still blocks the request. It is a *local*
 * destination, though, so the cleartext host gate accepts it.
 */
internal object SubscriptionTransportPolicy {

    /** The error text is fixed: an exception message must never echo the URL or its userinfo. */
    const val CLEARTEXT_CREDENTIALS = "Credentials cannot be sent over a cleartext connection"

    /** SEC-1: Dart's `cleartextHostRejected` — a credential-free remote cleartext URL is still refused. */
    const val CLEARTEXT_HOST = "Cleartext HTTP is only allowed for loopback or private network hosts"

    private val CREDENTIAL_HEADERS = setOf(
        "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key",
    )

    /** Device identifiers are not credentials, but still have no business on cleartext. */
    private val DEVICE_HEADERS = setOf("x-hwid", "x-device-os", "x-ver-os", "x-device-model")

    /** True only for transports that protect a credential in flight. */
    fun isProtected(url: String): Boolean =
        url.startsWith("https://", ignoreCase = true) || url.startsWith("content://", ignoreCase = true)

    /** Whether [url] contains URL userinfo (`user:password@host`), i.e. an embedded credential. */
    fun hasUserInfo(url: String): Boolean {
        val scheme = url.indexOf("://")
        if (scheme < 0) return false
        val authorityStart = scheme + 3
        val authorityEnd = url.indexOfAny(charArrayOf('/', '?', '#'), authorityStart)
            .let { if (it < 0) url.length else it }
        return '@' in url.substring(authorityStart, authorityEnd)
    }

    /** Drop credential-bearing headers on cleartext; keep everything else unchanged. */
    fun sanitizedHeaders(url: String, headers: List<Pair<String, String>>): List<Pair<String, String>> {
        if (isProtected(url)) return headers
        return headers.filterNot { (name, _) ->
            name.lowercase() in CREDENTIAL_HEADERS || name.lowercase() in DEVICE_HEADERS
        }
    }

    /**
     * The host of [url] (no userinfo, no port, an IPv6 literal still bracketed),
     * or null when [url] does not parse. Parsing is deliberately strict —
     * `java.net.URI` instead of a hand-rolled split — so a URL two parsers could
     * read differently (a stray `\` before the authority, say) is refused rather
     * than guessed at.
     */
    fun hostOf(url: String): String? =
        runCatching { URI(url).host }.getOrNull()?.takeIf { it.isNotEmpty() }

    /**
     * Whether [host] is a loopback/private/link-local IP literal, or `localhost`:
     * the same rule as Dart's `isLocalNetworkHost` (`transport_security.dart`,
     * SEC-1 + SECD-1) — the unspecified addresses (`0.0.0.0`, `::`, their
     * `::ffff:0.0.0.0` spelling) and the whole `0/8` block are never local.
     *
     * DNS names are deliberately not resolved: a name that resolves to a private
     * address later would be a DNS-rebinding surface, so only literals get the
     * local-network exception.
     */
    fun isLocalNetworkHost(host: String): Boolean {
        val normalized = host.trim().trim('[', ']').lowercase()
        if (normalized.isEmpty()) return false
        if (normalized == "localhost" || normalized.endsWith(".localhost")) return true
        return if (':' in normalized) isLocalIpv6(normalized) else isLocalIpv4(normalized)
    }

    /**
     * The fixed reason a request to [url] must not open a connection, or null
     * when it may. The credential reason wins over the host reason: it is the
     * more precise answer for a URL that carries its own credential.
     */
    fun cleartextRejection(url: String, headers: List<Pair<String, String>>): String? {
        if (isProtected(url)) return null
        if (hasUserInfo(url)) return CLEARTEXT_CREDENTIALS
        if (headers.any { it.first.lowercase() in CREDENTIAL_HEADERS }) return CLEARTEXT_CREDENTIALS
        val host = hostOf(url) ?: return CLEARTEXT_HOST
        return if (isLocalNetworkHost(host)) null else CLEARTEXT_HOST
    }

    /**
     * A cleartext request may proceed only when it carries neither URL userinfo
     * nor a credential header *and* names a local-network literal. Device headers
     * are stripped but do not block a credential-free local http subscription
     * (Dart's transport owns the same rule).
     */
    fun mayFetch(url: String, headers: List<Pair<String, String>>): Boolean =
        cleartextRejection(url, headers) == null

    private val IPV4 = Regex("""^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$""")

    /** Hex digits, dots and colons only: a numeric IPv6 literal, never a name to resolve. */
    private val IPV6 = Regex("""^[0-9a-f:.]+$""")

    /**
     * 10/8, 127/8, 172.16/12, 192.168/16, 169.254/16 and 100.64/10.
     *
     * PR-02: `0/8` ("this network") and the unspecified address are deliberately
     * absent. Dart's `_privateIpv4` (SECD-1, `transport_security.dart`) dropped
     * `a == 0` for the same reason — a dial to them reaches whatever the platform
     * decides — so the two halves now agree item by item.
     */
    private fun isLocalIpv4(host: String): Boolean {
        val groups = IPV4.matchEntire(host)?.groupValues ?: return false
        val octets = groups.subList(1, groups.size).map { it.toInt() }
        if (octets.any { it > 255 }) return false
        if (octets.all { it == 0 }) return false
        val a = octets[0]
        val b = octets[1]
        return a == 10 || a == 127 ||
            (a == 172 && b in 16..31) ||
            (a == 192 && b == 168) ||
            (a == 169 && b == 254) ||
            (a == 100 && b in 64..127)
    }

    /**
     * ::1, fc00::/7, fe80::/10 and ::ffff:a.b.c.d (which inherits the IPv4
     * decision); `::` and `::ffff:0.0.0.0` are unspecified, not local.
     */
    private fun isLocalIpv6(host: String): Boolean {
        if (!IPV6.matches(host)) return false
        val address = runCatching { InetAddress.getByName(host) }.getOrNull() ?: return false
        val raw = address.address
        if (raw.size == 4) return isLocalIpv4(dotted(raw.toList()))
        if (raw.size != 16) return false
        if (raw.all { it == 0.toByte() }) return false
        if (address.isLoopbackAddress) return true
        if ((raw[0].toInt() and 0xfe) == 0xfc) return true
        if (raw[0] == 0xfe.toByte() && (raw[1].toInt() and 0xc0) == 0x80) return true
        // ::ffff:a.b.c.d — an embedded IPv4 unspecified address stays refused (PR-02).
        if (isIpv4Mapped(raw)) return isLocalIpv4(dotted(raw.toList().subList(12, 16)))
        return false
    }

    /** Whether the 16-byte address is `::ffff:a.b.c.d` (RFC 4291 §2.5.5.2). */
    private fun isIpv4Mapped(raw: ByteArray): Boolean =
        raw.take(10).all { it == 0.toByte() } && raw[10] == 0xff.toByte() && raw[11] == 0xff.toByte()

    private fun dotted(bytes: List<Byte>): String = bytes.joinToString(".") { (it.toInt() and 0xff).toString() }
}
