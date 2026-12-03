package io.nekohasekai.sagernet.group

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * S-01/SEC-1: credentials and device identifiers must never ride a plaintext
 * subscription request, and a cleartext request must never leave for a remote
 * host — the same rule Dart's `transport_security.dart` enforces for its own
 * fetcher, so the two halves of the subscription path cannot disagree.
 */
class SubscriptionTransportPolicyTest {

    @Test
    fun `https and content transports protect credentials`() {
        assertTrue(SubscriptionTransportPolicy.isProtected("https://example.com/sub"))
        assertTrue(SubscriptionTransportPolicy.isProtected("HTTPS://example.com/sub"))
        assertTrue(SubscriptionTransportPolicy.isProtected("content://com.android.providers/downloads/sub"))
        assertFalse(SubscriptionTransportPolicy.isProtected("http://example.com/sub"))
        assertFalse(SubscriptionTransportPolicy.isProtected("HTTP://example.com/sub"))
    }

    @Test
    fun `credential headers are removed on cleartext but kept on https`() {
        val headers = listOf(
            "Authorization" to "Basic c2VjcmV0",
            "proxy-authorization" to "Basic c2VjcmV0",
            "Cookie" to "session=1",
            "x-hwid" to "device-1",
            "User-Agent" to "flrone",
        )
        val clear = SubscriptionTransportPolicy.sanitizedHeaders("http://192.168.1.7/sub", headers)
        assertEquals(listOf("User-Agent" to "flrone"), clear)
        assertEquals(headers, SubscriptionTransportPolicy.sanitizedHeaders("https://example.com/sub", headers))
        assertFalse(clear.any { it.second.contains("c2VjcmV0") })
        assertEquals(
            SubscriptionTransportPolicy.CLEARTEXT_CREDENTIALS,
            SubscriptionTransportPolicy.cleartextRejection("http://192.168.1.7/sub", headers),
        )
        val deviceOnly = listOf("x-hwid" to "device-1", "User-Agent" to "flrone")
        assertTrue(SubscriptionTransportPolicy.mayFetch("http://192.168.1.7/sub", deviceOnly))
        assertEquals(
            listOf("User-Agent" to "flrone"),
            SubscriptionTransportPolicy.sanitizedHeaders("http://192.168.1.7/sub", deviceOnly),
        )
    }

    @Test
    fun `url userinfo is a credential and blocks cleartext`() {
        assertTrue(SubscriptionTransportPolicy.hasUserInfo("http://user:pass@example.com/sub"))
        assertFalse(SubscriptionTransportPolicy.hasUserInfo("http://example.com/sub?next=http://u:p@x"))
        assertEquals(
            SubscriptionTransportPolicy.CLEARTEXT_CREDENTIALS,
            SubscriptionTransportPolicy.cleartextRejection("http://user:pass@example.com/sub", emptyList()),
        )
        // Even a local destination does not make an embedded credential safe.
        assertEquals(
            SubscriptionTransportPolicy.CLEARTEXT_CREDENTIALS,
            SubscriptionTransportPolicy.cleartextRejection("http://user:pass@127.0.0.1:9090/sub", emptyList()),
        )
        // https protects the credential instead of stripping it.
        assertTrue(SubscriptionTransportPolicy.mayFetch("https://user:pass@example.com/sub", emptyList()))
    }

    @Test
    fun `loopback cleartext is not trusted`() {
        assertFalse(SubscriptionTransportPolicy.isProtected("http://127.0.0.1:9090/sub"))
        assertFalse(
            SubscriptionTransportPolicy.mayFetch(
                "http://127.0.0.1:9090/sub", listOf("authorization" to "Basic x"),
            )
        )
        // Credential-free loopback is a local destination, not a credential path.
        assertTrue(SubscriptionTransportPolicy.mayFetch("http://127.0.0.1:9090/sub", emptyList()))
    }

    @Test
    fun `a credential-free remote cleartext url is refused`() {
        // SEC-1: the old rule let any credential-free http URL through and relied
        // on network_security_config to stop it at the socket.
        for (url in listOf(
            "http://example.com/sub",
            "http://8.8.8.8/sub",
            "http://sub.example.com:8080/sub",
            "HTTP://example.com/sub",
        )) {
            assertEquals(url, SubscriptionTransportPolicy.CLEARTEXT_HOST, SubscriptionTransportPolicy.cleartextRejection(url, emptyList()))
            assertFalse(url, SubscriptionTransportPolicy.mayFetch(url, listOf("User-Agent" to "flrone")))
        }
    }

    @Test
    fun `cleartext is allowed only for a local network literal`() {
        val local = listOf(
            "http://localhost/sub",
            "http://LOCALHOST/sub",
            "http://sub.localhost/sub",
            "http://127.0.0.1/sub",
            "http://127.9.9.9:9090/sub",
            "http://10.0.0.5/sub",
            "http://172.16.0.1/sub",
            "http://172.31.255.254/sub",
            "http://192.168.1.7/sub",
            "http://169.254.1.1/sub",
            "http://100.64.0.1/sub",
            "http://[::1]/sub",
            "http://[::1]:9090/sub",
            "http://[fc00::1]/sub",
            "http://[fd12::34]/sub",
            "http://[fe80::1]/sub",
            "http://[::ffff:192.168.1.7]/sub",
        )
        for (url in local) {
            assertTrue(url, SubscriptionTransportPolicy.isLocalNetworkHost(SubscriptionTransportPolicy.hostOf(url)!!))
            assertNull(url, SubscriptionTransportPolicy.cleartextRejection(url, emptyList()))
            assertTrue(url, SubscriptionTransportPolicy.mayFetch(url, emptyList()))
        }
        val remote = listOf(
            "http://example.com/sub",
            "http://sub.localhost.example.com/sub",
            "http://8.8.8.8/sub",
            "http://172.32.0.1/sub",
            "http://172.15.0.1/sub",
            "http://100.128.0.1/sub",
            "http://100.63.255.255/sub",
            "http://127.0.0.256/sub",
            // PR-02: 0/8 ("this network") is not local on either half — Dart's
            // `_privateIpv4` (SECD-1) dropped `a == 0`, so this Kotlin rule did too.
            "http://0.1.2.3/sub",
            "http://0.9.9.9/sub",
            "http://0.0.0.0/sub",
            "http://[::]/sub",
            "http://[::ffff:0.0.0.0]/sub",
            "http://[2001:db8::1]/sub",
        )
        for (url in remote) {
            assertEquals(url, SubscriptionTransportPolicy.CLEARTEXT_HOST, SubscriptionTransportPolicy.cleartextRejection(url, emptyList()))
            assertFalse(url, SubscriptionTransportPolicy.mayFetch(url, emptyList()))
        }
    }

    @Test
    fun `an unparsable url is refused instead of guessed at`() {
        // A backslash before the authority is read very differently by different
        // parsers; the gate must not pick one interpretation for the socket layer.
        // The authority looks like userinfo, so the credential reason answers first
        // — either way no connection is opened.
        assertNull(SubscriptionTransportPolicy.hostOf("http://example.com\\@127.0.0.1/sub"))
        assertEquals(
            SubscriptionTransportPolicy.CLEARTEXT_CREDENTIALS,
            SubscriptionTransportPolicy.cleartextRejection("http://example.com\\@127.0.0.1/sub", emptyList()),
        )
        assertFalse(SubscriptionTransportPolicy.mayFetch("http://example.com\\@127.0.0.1/sub", emptyList()))
        // A string that is not a URL at all cannot name a local destination.
        assertNull(SubscriptionTransportPolicy.hostOf("not a url"))
        assertEquals(
            SubscriptionTransportPolicy.CLEARTEXT_HOST,
            SubscriptionTransportPolicy.cleartextRejection("not a url", emptyList()),
        )
    }

    @Test
    fun `the fixed reasons never echo the url`() {
        val urls = listOf(
            "http://user:secret@example.com/token-path",
            "http://example.com/token-path?subscription=secret",
        )
        for (url in urls) {
            val reason = SubscriptionTransportPolicy.cleartextRejection(url, listOf("Cookie" to "session=secret"))
            assertTrue(reason != null)
            assertFalse(reason!!, reason.contains("example.com"))
            assertFalse(reason, reason.contains("secret"))
            assertFalse(reason, reason.contains("token-path"))
        }
    }
}
