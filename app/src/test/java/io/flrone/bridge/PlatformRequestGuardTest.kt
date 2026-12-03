package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * `platform_request` is called from Go-owned threads through JNI. The guard must turn any
 * thrown exception — from JSON parsing, Base64 decoding, notification calls or the tun bridge
 * — into a plain error string so nothing crosses back into C, while leaving success shapes
 * exactly as the duty produced them.
 */
class PlatformRequestGuardTest {

    @Test
    fun `a successful dispatch returns its exact answer`() {
        assertEquals("true", PlatformRequestGuard.guard("use_proc_fs") { "true" })
        assertEquals("", PlatformRequestGuard.guard("clear_dns_cache") { "" })
        assertEquals("""["x"]""", PlatformRequestGuard.guard("package_names_by_uid") { """["x"]""" })
    }

    @Test
    fun `an exception becomes a non-empty error string, never rethrown`() {
        val out = PlatformRequestGuard.guard("dns_exchange") {
            throw IllegalArgumentException("bad base64")
        }
        assertTrue(out.startsWith("platform_request failed: dns_exchange:"))
        assertTrue(out.contains("bad base64"))
    }

    @Test
    fun `an exception with no message still names the method and type`() {
        val out = PlatformRequestGuard.guard("send_notification") {
            throw NullPointerException()
        }
        assertTrue(out.startsWith("platform_request failed: send_notification:"))
        assertTrue(out.contains("NullPointerException"))
    }

    // S-11: the answer crosses back into Go and ends up in the core's log, so it must not quote the
    // raw exception text — a duty's failure names absolute paths, the address it dialled, package
    // names and UIDs. The local log keeps the unredacted cause.

    @Test
    fun `absolute paths never reach the core-facing string`() {
        val out = PlatformRequestGuard.guard("open_tun") {
            throw java.io.FileNotFoundException(
                "/data/user/0/io.flrone/files/documents/settings.json: open failed: EACCES",
            )
        }
        assertFalse(out, out.contains("/data/"))
        assertFalse(out, out.contains("settings.json"))
        assertTrue(out, out.contains("<path>"))
        assertTrue(out, out.contains("FileNotFoundException"))
    }

    @Test
    fun `public addresses are redacted and the failure stays diagnosable`() {
        val out = PlatformRequestGuard.guard("find_connection_owner") {
            throw IllegalStateException("no owner for 93.184.216.34:443 from 10.0.0.7:51234")
        }
        assertFalse(out, out.contains("93.184.216.34"))
        assertTrue(out, out.contains("<ip>"))
        // LogRedactor's policy keeps a private LAN literal (it is not a destination in the
        // sensitive sense, and the app's own connection screen shows them); the port and the
        // sentence around it survive, which is what makes the line useful.
        assertTrue(out, out.contains("10.0.0.7:51234"))
        assertTrue(out, out.contains("IllegalStateException"))
    }

    @Test
    fun `a credential-bearing url is redacted, and its secret never appears`() {
        val out = PlatformRequestGuard.guard("local_dns_lookup") {
            throw IllegalArgumentException("cannot resolve https://user:hunter2@example.com/path?token=abc")
        }
        assertFalse(out, out.contains("hunter2"))
        assertFalse(out, out.contains("token=abc"))
        assertTrue(out, out.contains("IllegalArgumentException"))
    }

    @Test
    fun `an ordinary message survives so the failure stays diagnosable`() {
        val out = PlatformRequestGuard.guard("dns_exchange") {
            throw IllegalArgumentException("bad base64")
        }
        assertTrue(out, out.contains("bad base64"))
        assertTrue(out, out.contains("IllegalArgumentException"))
    }

    @Test
    fun `the sanitizer is total and never throws`() {
        // A message that is nothing but a path, an empty message and a huge one: none may throw or
        // come back empty.
        assertEquals("<path>", PlatformRequestGuard.redact("/data/user/0/io.flrone/x"))
        assertTrue(PlatformRequestGuard.redact("").isEmpty())
        assertTrue(PlatformRequestGuard.redact("x".repeat(10_000)).isNotEmpty())
        assertTrue(PlatformRequestGuard.describe(RuntimeException()).contains("RuntimeException"))
    }
}
