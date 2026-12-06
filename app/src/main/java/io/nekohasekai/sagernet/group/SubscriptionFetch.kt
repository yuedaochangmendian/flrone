package io.nekohasekai.sagernet.group

import androidx.core.net.toUri
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.database.SubHttpVersion
import io.nekohasekai.sagernet.database.SubUserInfo
import io.nekohasekai.sagernet.ktx.HttpGetOptions
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.httpGet
import io.nekohasekai.sagernet.ktx.readableMessage
import java.io.ByteArrayOutputStream

/** GroupUpdater::fetch (GroupUpdater.cpp:448-463), plus the Android `content://` subscription URLs. */
object SubscriptionFetch {

    /** kMaxSubscriptionBytes (GroupUpdater.cpp:24). */
    const val MAX_BYTES = 64L * 1024 * 1024

    /** The body of an HTTP error status is logged up to this size. */
    private const val MAX_LOGGED_BODY = 4096

    /**
     * [error] is null on success; [subInfo] is what the headers and the body's head said ([SubscriptionMetadata]);
     * [contentDisposition] is the raw `Content-Disposition` header, used for the fallback name when neither the URL
     * nor the server's title names the subscription. The retired `routing` header is no longer read (one global
     * rule table); the field is kept as an empty value so existing callers/tests keep compiling. [headers],
     * [finalUrl] and [statusCode] let the host subscription seam answer Dart with the same response metadata the
     * Kotlin refresh sees; they are empty/0 for a failure that never reached a response.
     */
    class Result(
        @JvmField val body: String,
        @JvmField val subInfo: SubUserInfo,
        @JvmField val error: String?,
        @JvmField val routing: String = "",
        @JvmField val contentDisposition: String = "",
        /** Response headers with lower-cased names; empty for `content://` and for failures without a response. */
        @JvmField val headers: Map<String, String> = emptyMap(),
        /** The URL that answered after redirects; the request URL for `content://`. */
        @JvmField val finalUrl: String = "",
        /** HTTP status of [finalUrl]; 0 when no HTTP response was reached. */
        @JvmField val statusCode: Int = 0,
    )

    fun fetch(url: String, rawName: String, identity: RequestIdentity): Result {
        // ImportUrl names the request by its URL, whose userinfo is the Basic auth credential.
        val name = withoutUserInfo(rawName)
        Logs.i(">>>>>>>> " + app.getString(R.string.subs_requesting, name))
        // A content:// URL is attacker-influenced input (an imported profile, a QR, a backup) and the
        // ContentResolver would open any provider this app can reach, including its own FileProvider. It
        // is readable only when the user's SAF grant for it was persisted (see [contentAccessRejection]).
        val result = if (url.startsWith("content://", ignoreCase = true)) {
            contentAccessRejection(url)?.let { Result("", SubUserInfo(), it, finalUrl = url) }
                ?: readContent(url)
        } else {
            request(url, identity)
        }
        if (result.error != null) {
            val reason = withoutUrls(result.error, url)
            // The body is returned to the error UI; it must not reach the log: a panel can
            // echo the request's token or userinfo, and withoutUrls only rewrites URL-shaped
            // tokens.
            Logs.w("<<<<<<<< " + app.getString(R.string.subs_request_error, name, reason))
            return Result(
                "", SubUserInfo(), reason, result.routing, result.contentDisposition,
                result.headers, result.finalUrl, result.statusCode,
            )
        }
        Logs.i("<<<<<<<< " + app.getString(R.string.subs_request_finished, name))
        if (result.subInfo.serverInterval > 0) {
            Logs.i(app.getString(R.string.subs_server_interval, result.subInfo.serverInterval))
        }
        return result
    }

    private val URL = Regex("""[A-Za-z][A-Za-z0-9+.\-]*://[^\s"'<>]+""")

    private val USER_INFO = Regex("""([A-Za-z][A-Za-z0-9+.\-]*://)[^/?#\s]*@""")

    private fun withoutUserInfo(text: String): String = USER_INFO.replace(text, "$1")

    /** withoutUrls (GroupUpdater.cpp): an HTTP error text can embed the request or redirect URL, and with it the subscription token. */
    private fun withoutUrls(text: String, url: String): String {
        fun hostOf(u: String): String = runCatching { u.toUri().host }.getOrNull()?.takeIf { it.isNotEmpty() } ?: "\u2026"
        var redacted = text
        if (url.isNotEmpty()) redacted = redacted.replace(url, hostOf(url))
        return URL.replace(redacted) { hostOf(it.value) }
    }

    private fun request(url: String, identity: RequestIdentity): Result {
        // S-01/SEC-1: never put Basic auth / device-identifying credentials on a
        // cleartext request, and never open a cleartext connection to a remote
        // host at all (the gate is this app's rule; network_security_config is
        // only the OS-level backstop). The fixed reason carries no URL, userinfo
        // or header value.
        val offered = identity.headers()
        SubscriptionTransportPolicy.cleartextRejection(url, offered)?.let {
            return Result("", SubUserInfo(), it)
        }
        val headers = SubscriptionTransportPolicy.sanitizedHeaders(url, offered)
        val response = httpGet(
            url,
            HttpGetOptions(
                userAgent = identity.userAgent,
                headers = headers,
                maxBytes = MAX_BYTES,
                tlsVersion = identity.tlsVersion,
                http2 = identity.httpVersion != SubHttpVersion.HTTP11,
                // Re-apply the transport gate to every redirect hop: the header list was
                // computed for the first URL, and an http:// subscription could otherwise
                // redirect to a remote http:// host. Per-hop headers also strip device
                // identifiers on a cleartext hop instead of replaying them.
                redirectRejection = { target ->
                    SubscriptionTransportPolicy.cleartextRejection(
                        target,
                        SubscriptionTransportPolicy.sanitizedHeaders(target, offered),
                    )
                },
                headersFor = { target -> SubscriptionTransportPolicy.sanitizedHeaders(target, offered) },
            ),
        )
        if (!response.ok) {
            val body = String(response.data, 0, minOf(response.data.size, MAX_LOGGED_BODY), Charsets.UTF_8)
            return Result(
                body, SubUserInfo(), response.error,
                headers = response.headerMap(),
                finalUrl = response.finalUrl,
                statusCode = response.statusCode,
            )
        }
        val body = try {
            decodeBody(response.data)
        } catch (e: Exception) {
            return Result(
                "", SubUserInfo(), e.readableMessage,
                headers = response.headerMap(),
                finalUrl = response.finalUrl,
                statusCode = response.statusCode,
            )
        }
        return Result(
            body,
            SubscriptionMetadata.read(response::header, body),
            null,
            contentDisposition = response.header("Content-Disposition"),
            headers = response.headerMap(),
            finalUrl = response.finalUrl,
            statusCode = response.statusCode,
        )
    }

    private fun decodeBody(bytes: ByteArray): String = SubscriptionCompression.decodeToString(bytes)

    /**
     * Why a `content://` subscription must not be opened, or null when it may be (`null` for every other
     * scheme, whose gate is [SubscriptionTransportPolicy]). `ContentResolver.openInputStream` would otherwise
     * read any provider this app can reach — this app's own FileProvider (the exported log cache) or any
     * exported third-party provider — so the URI must be a document covered by a persisted SAF read grant.
     */
    fun contentAccessRejection(url: String): String? =
        if (url.startsWith("content://", ignoreCase = true)) {
            SubscriptionContentUris.rejection(url, persistedReadGrants())
        } else {
            null
        }

    /** The persisted SAF read grants as URI strings; empty when the platform refuses the query. */
    private fun persistedReadGrants(): List<String> = runCatching {
        app.contentResolver.persistedUriPermissions
            .filter { it.isReadPermission }
            .map { it.uri.toString() }
    }.getOrElse {
        Logs.w(it)
        emptyList()
    }

    private fun readContent(url: String): Result = try {
        val input = app.contentResolver.openInputStream(url.toUri()) ?: error("cannot open $url")
        val out = ByteArrayOutputStream()
        input.use {
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = it.read(buffer)
                if (read < 0) break
                out.write(buffer, 0, read)
                if (out.size() > MAX_BYTES) error(app.getString(R.string.subs_response_too_large, MAX_BYTES / (1024 * 1024)))
            }
        }
        val body = decodeBody(out.toByteArray())
        Result(body, SubscriptionMetadata.read({ "" }, body), null, finalUrl = url, statusCode = 200)
    } catch (e: Exception) {
        Result("", SubUserInfo(), e.readableMessage, finalUrl = url)
    }
}
