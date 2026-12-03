package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * S-13: the remote branch of the import surface (deep link / shared document / pasted
 * `sing-box://import-remote-profile?url=…`) turns an unsolicited URL into a subscription draft that
 * the app fetches after the first save. These pin the address classes refused before that draft can
 * be saved, using the same [io.nekohasekai.sagernet.route.UrlSafety] rules the rule-set mirror link
 * already applies.
 *
 * No DNS happens here: [ImportedRemoteUrl.requireImportable] is the syntax/address half only, so
 * every case below is a literal host.
 */
class ImportedRemoteUrlTest {

    private fun refused(url: String): String {
        val error = assertThrows(IllegalArgumentException::class.java) {
            ImportedRemoteUrl.requireImportable(url)
        }
        return error.message.orEmpty()
    }

    @Test
    fun `a public subscription link is accepted and trimmed`() {
        assertEquals(
            "https://subs.example.com/api/v1/client/subscribe?token=abc",
            ImportedRemoteUrl.requireImportable("  https://subs.example.com/api/v1/client/subscribe?token=abc  "),
        )
        assertEquals("http://subs.example.com/x", ImportedRemoteUrl.requireImportable("http://subs.example.com/x"))
    }

    @Test
    fun `this device is refused`() {
        // Loopback, the unspecified address and the names that mean "me".
        for (url in listOf(
            "http://127.0.0.1:9090/configs",
            "http://127.1.2.3/sub",
            "http://localhost:8080/sub",
            "http://sub.localhost/sub",
            "http://0.0.0.0:9090/sub",
            "http://[::1]:9090/sub",
            "http://[::]/sub",
        )) {
            assertEquals(url, ImportedRemoteUrl.REFUSED, refused(url))
        }
    }

    @Test
    fun `link-local and cloud metadata are refused`() {
        for (url in listOf(
            "http://169.254.169.254/latest/meta-data/",
            "http://169.254.1.1/sub",
            "http://[fe80::1]/sub",
        )) {
            assertEquals(url, ImportedRemoteUrl.REFUSED, refused(url))
        }
    }

    @Test
    fun `private networks and their special ranges are refused`() {
        for (url in listOf(
            "http://10.0.0.5:8080/sub",
            "http://172.16.3.4/sub",
            "http://172.31.255.254/sub",
            "http://192.168.1.10/sub",
            "http://100.64.0.1/sub", // CGNAT
            "http://198.18.0.1/sub", // benchmark range, and the app's own fake-DNS VLAN
            "http://240.0.0.1/sub",
            "http://[fd00::1]/sub", // unique-local
        )) {
            assertEquals(url, ImportedRemoteUrl.REFUSED, refused(url))
        }
    }

    @Test
    fun `a private target on https is refused too`() {
        // The transport is not the point: the app must not talk to the LAN on an import's behalf.
        assertEquals(ImportedRemoteUrl.REFUSED, refused("https://192.168.1.10/sub"))
        assertEquals(ImportedRemoteUrl.REFUSED, refused("https://127.0.0.1/sub"))
    }

    @Test
    fun `a name without a dot cannot be public and is refused`() {
        // A single label only resolves through a search domain, which is the LAN case.
        assertEquals(ImportedRemoteUrl.REFUSED, refused("http://intranet/sub"))
    }

    @Test
    fun `a link that is not a fetchable http url gets the input error, not the SSRF one`() {
        for (url in listOf(
            "ftp://subs.example.com/sub",
            "http://user:pass@subs.example.com/sub",
            "file:///data/local/tmp/sub",
            "not a url at all",
        )) {
            val message = refused(url)
            assertEquals(url, ImportedRemoteUrl.NOT_A_REMOTE_URL, message)
        }
    }

    @Test
    fun `the refusal never echoes the host it refused`() {
        // The reason is fixed text: an import log must not repeat where the link pointed.
        val message = refused("http://192.168.1.10:8080/very-secret-path")
        assertFalse(message, message.contains("192.168.1.10"))
        assertFalse(message, message.contains("very-secret-path"))
        assertTrue(message, message.contains("group editor"))
    }
}