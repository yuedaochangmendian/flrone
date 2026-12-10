package io.flrone.bridge

import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.document.link.LinkParser
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ui.settings.SettingChecks

/**
 * The one URL check the host still owns: the subscription URL an editor creates a group with.
 *
 * This is the whole live surface of the deleted `validation/Validation.kt`. That file held the desktop field
 * grammar (`Validation.cpp`), and after the Go kernel took over the profile editor's field checks
 * (`profileValidate`) its only production caller was `Validation.url(text, SettingChecks.HTTP, Empty.Required)`
 * in [FlroneProfiles]. The rule moved here with the same accept/reject semantics and the same message strings;
 * the rest of the grammar is gone.
 *
 * The rule (`Validation.url`, QUrl TolerantMode, `link/LinkParser`):
 *  - [text] is trimmed; blank is a failure ("required", `Empty.Required`);
 *  - any whitespace anywhere is a failure before parsing;
 *  - the parsed scheme must be one of [schemes] (http/https), compared case-insensitively;
 *  - a port typed after the authority must parse as 1..65535;
 *  - the parsed URL must be valid and carry both a scheme and a host.
 *
 * [verdict] is the pure decision (unit-tested off-device); [error] maps it to the user-facing sentence from the
 * same `R.string.validation_*` resources, so the message text matches what the deleted check produced.
 */
internal object SubscriptionUrlCheck {

    /** The possible outcomes, in the order the checks run; [Accepted] is the only success. */
    internal enum class Verdict {
        Accepted,

        /** Blank text -> "This field is required." (`Empty.Required`). */
        Required,

        /** Any whitespace -> "Must not contain spaces." */
        Spaces,

        /** Scheme outside the allowlist -> "Must be a URL starting with http:// or https://." */
        Scheme,

        /** A port after the authority outside 1..65535 -> "Must be a port number from 1 to 65535." */
        Port,

        /** No scheme or host after parsing -> "Not a valid URL." */
        Invalid,
    }

    /** The scheme allowlist a subscription URL must carry (`SettingChecks.HTTP`). */
    val SCHEMES: List<String> = SettingChecks.HTTP

    /** The pure decision for [text]; [schemes] empty means "any scheme", as the deleted `Validation.url` did. */
    fun verdict(text: String, schemes: List<String> = SCHEMES): Verdict {
        val t = text.trim()
        if (t.isEmpty()) return Verdict.Required
        if (t.any { it.isWhitespace() }) return Verdict.Spaces
        val url = LinkParser.parse(t)
        if (schemes.isNotEmpty() && schemes.none { it.equals(url.scheme, ignoreCase = true) }) return Verdict.Scheme
        val port = urlPort(t)
        if (port.isNotEmpty() && !validPort(port)) return Verdict.Port
        if (!url.isValid || url.scheme.isEmpty() || url.host.isEmpty()) return Verdict.Invalid
        return Verdict.Accepted
    }

    /** The user-facing sentence for [text], or "" when it is acceptable; the reply the editor shows verbatim. */
    fun error(text: String, schemes: List<String> = SCHEMES): String =
        sentence(verdict(text, schemes), schemes) { id, args ->
            if (args.isEmpty()) app.getString(id) else app.getString(id, *args)
        }

    /**
     * The sentence for a [verdict], resolved through [lookup] (`app.getString` on device, a fake in unit tests).
     * Kept separate from [error] so the resource composition is testable without an Android runtime.
     */
    fun sentence(
        verdict: Verdict,
        schemes: List<String>,
        lookup: (Int, Array<out Any>) -> String,
    ): String = when (verdict) {
        Verdict.Accepted -> ""
        Verdict.Required -> lookup(R.string.validation_required, emptyArray())
        Verdict.Spaces -> lookup(R.string.validation_no_spaces, emptyArray())
        Verdict.Port -> lookup(R.string.validation_port, emptyArray())
        Verdict.Invalid -> lookup(R.string.validation_url, emptyArray())
        Verdict.Scheme -> {
            // "Must be a URL starting with http:// or https://." — one scheme is named directly, two or more
            // join through validation_list_or, as the deleted check spelled it.
            val shown = schemes.map { it.lowercase() + "://" }
            val list = if (shown.size == 1) {
                shown[0]
            } else {
                lookup(R.string.validation_list_or, arrayOf(shown.dropLast(1).joinToString(", "), shown.last()))
            }
            lookup(R.string.validation_url_scheme, arrayOf(list))
        }
    }

    /** The port text of a URL's authority, or "" when "://" does not directly follow the scheme. */
    private fun urlPort(t: String): String {
        val sep = t.indexOf("://")
        val letterFirst = sep > 0 && asciiAlnum(t[0]) && !digit(t[0])
        if (!letterFirst || !(0 until sep).all { val c = t[it]; asciiAlnum(c) || c == '+' || c == '-' || c == '.' }) return ""
        var end = sep + 3
        while (end < t.length && t[end] != '/' && t[end] != '?' && t[end] != '#') end++
        var host = t.substring(sep + 3, end)
        host = host.substring(host.lastIndexOf('@') + 1)
        if (host.startsWith('[')) {
            val close = host.indexOf(']')
            if (close < 0 || close + 1 >= host.length || host[close + 1] != ':') return ""
            return host.substring(close + 2)
        }
        val colon = host.lastIndexOf(':')
        return if (colon < 0) "" else host.substring(colon + 1)
    }

    /** Decimal digits only, then 1..65535; the deleted check ran `parseLong` and the same range. */
    private fun validPort(text: String): Boolean {
        if (text.isEmpty() || !text.all(::digit)) return false
        val value = text.toLongOrNull() ?: return false
        return value in 1..65535
    }

    private fun digit(c: Char) = c in '0'..'9'

    private fun asciiAlnum(c: Char) = c in '0'..'9' || c in 'a'..'z' || c in 'A'..'Z'
}
