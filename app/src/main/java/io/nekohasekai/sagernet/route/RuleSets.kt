package io.nekohasekai.sagernet.route

import java.util.zip.CRC32

object RuleSets {
    const val ADBLOCK_TAG = "throne-adblocksingbox"
    const val ADBLOCK_URL = "https://raw.githubusercontent.com/appshubcc/bett-rules/" +
        "6c94c585ffd997c9748508fad991c39377c6e333/geo/geosite/category-ads-all.srs"

    /** ruleset_mirror values (Const.hpp:51-61). */
    const val MIRROR_GITHUB = 0
    const val MIRROR_CLOUDFLARE = 1
    const val MIRROR_GCORE = 2
    const val MIRROR_QUANTIL = 3
    const val MIRROR_FASTLY = 4
    const val MIRROR_CDN = 5

    /** An http(s) URL whose file name contains ".srs" (get_rule_set_name, RouteRule.h:90-97). */
    fun isUrl(entry: String): Boolean {
        val parts = UrlText.parse(entry.trim()) ?: return false
        if (parts.scheme != "http" && parts.scheme != "https") return false
        return UrlText.fileName(entry.trim()).contains(".srs")
    }

    /**
     * The rule-set tag of a rule_set entry: names unchanged; URLs become `<file with .srs→-srs>-<crc32 of the URL>`.
     * The desktop hashes with qHash, but the tag only has to be stable and shared by the rule and its definition.
     */
    fun tagFor(entry: String): String {
        val e = entry.trim()
        if (!isUrl(e)) return e
        val crc = CRC32().apply { update(e.toByteArray(Charsets.UTF_8)) }.value
        return UrlText.fileName(e).replace(".srs", "-srs") + "-" + java.lang.Long.toHexString(crc).padStart(8, '0')
    }

    /**
     * get_jsdelivr_link (generate.h:65-96): raw.githubusercontent.com URLs through the chosen jsDelivr mirror.
     *
     * The result is fetched (a remote routing profile's rule-set list), and [url] can come from
     * an imported document, so this validates both the input and the
     * rewritten link through [UrlSafety]. It throws [IllegalArgumentException] on a refused URL
     * rather than answering something unvalidated — a caller that fetches the answer must not be
     * able to skip the check by using this function.
     */
    fun mirrorLink(url: String, mirror: Int): String {
        val checked = UrlSafety.requirePublicHttp(url)
        if (mirror == MIRROR_GITHUB) return checked
        val parts = UrlText.parse(checked) ?: return checked
        if (parts.host != "raw.githubusercontent.com") return checked
        val sb = StringBuilder(
            when (mirror) {
                MIRROR_GCORE -> "https://gcore.jsdelivr.net/gh"
                MIRROR_QUANTIL -> "https://quantil.jsdelivr.net/gh"
                MIRROR_FASTLY -> "https://fastly.jsdelivr.net/gh"
                MIRROR_CDN -> "https://cdn.jsdelivr.net/gh"
                else -> "https://testingcf.jsdelivr.net/gh"
            }
        )
        var index = 0
        for (segment in parts.path.split('/')) {
            if (segment.isEmpty()) continue
            sb.append(if (index == 2) '@' else '/').append(segment)
            index++
        }
        // The mirror host is a constant, but validating the joined link keeps the invariant local:
        // whatever this function answers has passed the fence.
        return UrlSafety.requirePublicHttp(sb.toString())
    }
}
