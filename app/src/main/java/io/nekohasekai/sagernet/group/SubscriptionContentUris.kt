package io.nekohasekai.sagernet.group

import java.net.URI
import java.net.URLDecoder

/**
 * The SAF-origin gate for `content://` subscription URLs.
 *
 * A subscription URL is attacker-influenced input: an imported profile, a QR code or a backup can name any
 * `content://` URI the app can reach, and `ContentResolver.openInputStream` would then read this app's own
 * FileProvider (the exported log cache) or any exported third-party provider. The URL is admitted only when the
 * app holds a persisted SAF read grant for it, or for a document URI built from a persisted tree grant — exactly
 * the access the system let the user grant. Everything else is refused before a stream is opened.
 *
 * No Android class is referenced, so the whole gate is a JVM unit test.
 */
object SubscriptionContentUris {

    /** The URL is not a well-formed `content://` document URI. */
    const val MALFORMED = "This is not a readable content:// subscription URL"

    /** The URI is well-formed but no persisted SAF read grant covers it. */
    const val NOT_GRANTED = "The app has no persisted access to this subscription file"

    /**
     * Why [url] must not be opened through the app's ContentResolver, or null when [persistedReadGrants] (the
     * `uri.toString()` of the app's persisted `UriPermission`s) covers it.
     */
    fun rejection(url: String, persistedReadGrants: Collection<String>): String? {
        val target = parse(url) ?: return MALFORMED
        return if (persistedReadGrants.any { covers(it, target) }) null else NOT_GRANTED
    }

    private class ContentUri(
        val authority: String,
        val path: String,
        val query: String?,
    )

    private fun parse(raw: String): ContentUri? {
        val text = raw.trim()
        if (!text.startsWith("content://", ignoreCase = true)) return null
        val uri = runCatching { URI(text) }.getOrNull() ?: return null
        if (!uri.scheme.equals("content", ignoreCase = true)) return null
        // A content URI has no userinfo; `content://user@host/path` would read as a different provider than it
        // prints as, so refuse it rather than guess.
        if (uri.rawUserInfo != null) return null
        val authority = uri.rawAuthority ?: return null
        if (authority.isEmpty() || authority.any { it.isWhitespace() || it == '\\' || it == '@' }) return null
        val path = uri.rawPath.orEmpty()
        if (path.isEmpty() || path == "/") return null
        return ContentUri(authority.lowercase(), path, uri.rawQuery)
    }

    /**
     * Whether [grant] (a persisted permission URI) covers [target]. A document grant covers exactly that
     * document; a tree grant covers the `/tree/<tree>/document/<doc>` URIs whose document id sits below the
     * tree id.
     */
    private fun covers(grant: String, target: ContentUri): Boolean {
        val permitted = parse(grant) ?: return false
        if (permitted.authority != target.authority) return false
        if (permitted.path == target.path && sameQuery(permitted.query, target.query)) {
            // A tree URI is a grant, not a readable document; only document URIs are admitted.
            return treeId(target.path) == null
        }
        // An exact match is the only grant for a document. A tree grant is a `/tree/<id>` URI; Android
        // authorizes only the `/tree/<id>/document/<doc>` URIs built from it, never a bare `/document/<doc>`
        // or the tree URI itself, so only that form is covered here.
        val treeSegment = treeId(permitted.path) ?: return false
        if (target.query != null && target.query.isNotEmpty()) return false
        val targetTree = treeDocument(target.path) ?: return false
        val tree = decode(treeSegment) ?: return false
        val targetTreeId = decode(targetTree.first) ?: return false
        if (tree != targetTreeId) return false
        val document = decode(targetTree.second) ?: return false
        if (!safeId(tree) || !safeId(document)) return false
        return document == tree || document.startsWith("$tree/")
    }

    private fun sameQuery(a: String?, b: String?): Boolean =
        a == b || (a.isNullOrEmpty() && b.isNullOrEmpty())

    /** The id of a path that is exactly `/tree/<id>`; a document URI is not a tree grant. */
    private fun treeId(path: String): String? {
        val segments = segments(path) ?: return null
        return if (segments.size == 2 && segments[0] == "tree") segments[1] else null
    }

    /** The tree id and document id of `/tree/<tree>/document/<doc>`, the form a tree grant authorizes. */
    private fun treeDocument(path: String): Pair<String, String>? {
        val segments = segments(path) ?: return null
        return if (segments.size == 4 && segments[0] == "tree" && segments[2] == "document") {
            segments[1] to segments[3]
        } else {
            null
        }
    }

    private fun segments(path: String): List<String>? {
        if (!path.startsWith("/")) return null
        val parts = path.substring(1).split('/')
        if (parts.any { it.isEmpty() }) return null
        return parts
    }

    /** Percent-decode a SAF id; a malformed escape makes the grant unusable rather than being guessed at. */
    private fun decode(segment: String): String? = runCatching {
        // URLDecoder applies form semantics to `+`; a SAF id may contain a literal plus, so protect it first.
        URLDecoder.decode(segment.replace("+", "%2B"), "UTF-8")
    }.getOrNull()

    /** A decoded SAF id must not smuggle path traversal or a NUL into the provider. */
    private fun safeId(id: String): Boolean =
        id.isNotEmpty() && id.none { it == '\u0000' || it == '\\' } &&
            id.split('/').none { it.isEmpty() || it == "." || it == ".." }
}
