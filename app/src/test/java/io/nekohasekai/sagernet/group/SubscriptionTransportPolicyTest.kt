package io.nekohasekai.sagernet.group

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** S-01: credentials and device identifiers must never ride a plaintext subscription request. */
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
        val clear = SubscriptionTransportPolicy.sanitizedHeaders("http://example.com/sub", headers)
        assertEquals(listOf("User-Agent" to "flrone"), clear)
        assertEquals(headers, SubscriptionTransportPolicy.sanitizedHeaders("https://example.com/sub", headers))
        assertFalse(SubscriptionTransportPolicy.mayFetch("http://example.com/sub", headers))
        assertFalse(clear.any { it.second.contains("c2VjcmV0") })
        val deviceOnly = listOf("x-hwid" to "device-1", "User-Agent" to "flrone")
        assertTrue(SubscriptionTransportPolicy.mayFetch("http://example.com/sub", deviceOnly))
        assertEquals(
            listOf("User-Agent" to "flrone"),
            SubscriptionTransportPolicy.sanitizedHeaders("http://example.com/sub", deviceOnly),
        )
    }

    @Test
    fun `url userinfo is a credential and blocks cleartext`() {
        assertTrue(SubscriptionTransportPolicy.hasUserInfo("http://user:pass@example.com/sub"))
        assertFalse(SubscriptionTransportPolicy.hasUserInfo("http://example.com/sub?next=http://u:p@x"))
        assertFalse(SubscriptionTransportPolicy.mayFetch("http://user:pass@example.com/sub", emptyList()))
        assertTrue(SubscriptionTransportPolicy.mayFetch("http://example.com/sub", listOf("User-Agent" to "flrone")))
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
    }
}
