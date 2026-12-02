package io.nekohasekai.sagernet.group

/**
 * S-01: the host-side subscription edge must never put credentials or device
 * identifiers on a plaintext connection. Dart's `SubscriptionHttpTransport`
 * owns the same rule for the Flutter fetcher; Android's network security
 * config only covers Android-side clients, so the rule is repeated here as a
 * pure policy that a JVM test can pin.
 *
 * Loopback is not treated as secure: a `http://127.0.0.1` URL from an imported
 * document is an SSRF surface, not a trusted local service.
 */
internal object SubscriptionTransportPolicy {

    /** The error text is fixed: an exception message must never echo the URL or its userinfo. */
    const val CLEARTEXT_CREDENTIALS = "Credentials cannot be sent over a cleartext connection"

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
     * A cleartext request may proceed only when it carries neither URL userinfo
     * nor a credential header. Device headers are stripped but do not block a
     * credential-free http subscription (Dart's transport owns the same rule).
     */
    fun mayFetch(url: String, headers: List<Pair<String, String>>): Boolean =
        isProtected(url) || (!hasUserInfo(url) && headers.none { it.first.lowercase() in CREDENTIAL_HEADERS })
}
