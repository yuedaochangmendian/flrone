package io.flrone.bridge

import io.nekohasekai.sagernet.route.UrlSafety
import java.net.URI

/**
 * S-13: the remote-profile edge of the import surface must not let *unsolicited* input point the
 * app at this device or its network.
 *
 * A deep link, a shared document or a pasted `sing-box://import-remote-profile?url=…` becomes an
 * editor draft with `remote: true` and `autoUpdate: true` ([FlroneProfiles.decode]), and the first
 * save makes the subscription fetcher call that URL. Without a check, `http://127.0.0.1:<port>/`
 * reaches anything else listening on the phone (the app's own API and dashboard included),
 * `http://192.168.x.x/` or `http://10.x.x.x/` probes the LAN, and `169.254.169.254` is the cloud
 * metadata address. That is the same class of input [UrlSafety] already refuses for rule-set
 * mirror links, so this edge reuses it instead of growing a second address table.
 *
 * The check is [UrlSafety.requirePublicHttp] and deliberately **not** its resolution half: it runs
 * while the draft is built (no DNS on the import path), and a DNS name that resolves to a private
 * address later is handled at fetch time by the subscription transport policy. Refusing the draft
 * is the "validate before save" half this finding asks for; a user who really runs a LAN
 * subscription can still type the URL into the group editor, which is a deliberate act rather
 * than a link that does it for them.
 *
 * Pure JVM (no Android type is touched): `ImportedRemoteUrlTest` pins every address class.
 */
internal object ImportedRemoteUrl {

    /** The one text for the SSRF refusal; it names the class of target and the way forward. */
    const val REFUSED =
        "This link points at a local or private network address. " +
            "Add the subscription manually from the group editor if you trust that server."

    /** The ordinary input error: not a fetchable http(s) URL at all (userinfo, no host, …). */
    const val NOT_A_REMOTE_URL = "This is not a usable http or https subscription link."

    /**
     * Validates the remote URL of an imported draft and answers it trimmed.
     *
     * Throws [IllegalArgumentException] with a fixed, echo-free message: the raw reason names the
     * host, which is exactly what an import log should not repeat.
     */
    fun requireImportable(url: String): String {
        val trimmed = url.trim()
        try {
            UrlSafety.requirePublicHttp(trimmed)
        } catch (refused: IllegalArgumentException) {
            // Two different answers, so the user is not told "local network" for a typo: the
            // shape check is the same one UrlSafety applies before its address rules, so the two
            // cannot disagree about which half refused.
            throw IllegalArgumentException(
                if (isPlainHttpUrl(trimmed)) REFUSED else NOT_A_REMOTE_URL,
                refused,
            )
        }
        return trimmed
    }

    /** http(s), a host, and no `user:password@` — the questions UrlSafety asks before addresses. */
    private fun isPlainHttpUrl(raw: String): Boolean = runCatching {
        val uri = URI(raw)
        val scheme = uri.scheme?.lowercase()
        (scheme == "http" || scheme == "https") &&
            uri.rawUserInfo.isNullOrEmpty() &&
            !uri.host.isNullOrEmpty()
    }.getOrDefault(false)
}