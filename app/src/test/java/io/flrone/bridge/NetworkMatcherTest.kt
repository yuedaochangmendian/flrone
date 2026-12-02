package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkMatcherTest {

    // --- parseIPv4 ----------------------------------------------------------

    @Test
    fun `parseIPv4 accepts a normal address`() {
        assertEquals(0xC0A8010AL, NetworkMatcher.parseIPv4("192.168.1.10"))
    }

    @Test
    fun `parseIPv4 rejects junk`() {
        assertNull(NetworkMatcher.parseIPv4(""))
        assertNull(NetworkMatcher.parseIPv4("not.an.ip"))
        assertNull(NetworkMatcher.parseIPv4("1.2.3"))
        assertNull(NetworkMatcher.parseIPv4("1.2.3.4.5"))
        assertNull(NetworkMatcher.parseIPv4("256.1.1.1"))
        assertNull(NetworkMatcher.parseIPv4("1.2.3.x"))
        assertNull(NetworkMatcher.parseIPv4("::1"))
        assertNull(NetworkMatcher.parseIPv4("1.2.3.4/24"))
    }

    @Test
    fun `parseIPv4 accepts leading zeros as digits`() {
        // "01" matches the 1-3 digit pattern; 1*0^2+1 = 1.
        assertEquals(0x01010101L, NetworkMatcher.parseIPv4("01.1.1.1"))
    }

    // --- matches (exact / CIDR) ----------------------------------------------

    @Test
    fun `exact rule matches only that address`() {
        assertTrue(NetworkMatcher.matches("10.0.0.5", "10.0.0.5"))
        assertFalse(NetworkMatcher.matches("10.0.0.6", "10.0.0.5"))
    }

    @Test
    fun `cidr rule matches inside and outside`() {
        assertTrue(NetworkMatcher.matches("192.168.1.55", "192.168.1.0/24"))
        assertFalse(NetworkMatcher.matches("192.168.2.55", "192.168.1.0/24"))
        assertTrue(NetworkMatcher.matches("10.255.255.255", "10.0.0.0/8"))
        assertFalse(NetworkMatcher.matches("11.0.0.1", "10.0.0.0/8"))
    }

    @Test
    fun `zero prefix matches everything`() {
        assertTrue(NetworkMatcher.matches("8.8.8.8", "0.0.0.0/0"))
    }

    @Test
    fun `host rule without slash is the host itself`() {
        assertTrue(NetworkMatcher.matches("192.168.1.10", "192.168.1.10/32"))
        assertFalse(NetworkMatcher.matches("192.168.1.11", "192.168.1.10/32"))
    }

    @Test
    fun `bad inputs never match`() {
        assertFalse(NetworkMatcher.matches("", "10.0.0.0/8"))
        assertFalse(NetworkMatcher.matches("10.0.0.1", ""))
        assertFalse(NetworkMatcher.matches("10.0.0.1", "garbage"))
        assertFalse(NetworkMatcher.matches("10.0.0.1", "10.0.0.0/33"))
        assertFalse(NetworkMatcher.matches("10.0.0.1", "10.0.0.0/x"))
        assertFalse(NetworkMatcher.matches("::1", "10.0.0.0/8"))
    }

    // --- gateway rules --------------------------------------------------------

    @Test
    fun `gateway rule matches the gateway address`() {
        assertTrue(NetworkMatcher.matches("192.168.1.1", "gateway:192.168.1.1"))
        assertTrue(NetworkMatcher.matches("192.168.1.1", "GATEWAY:192.168.1.1"))
        assertFalse(NetworkMatcher.matches("192.168.1.2", "gateway:192.168.1.1"))
    }

    @Test
    fun `gateway cidr rule matches the gateway range`() {
        assertTrue(NetworkMatcher.matches("192.168.1.1", "gateway:192.168.1.0/24"))
        assertFalse(NetworkMatcher.matches("10.0.0.1", "gateway:192.168.1.0/24"))
    }

    @Test
    fun `gateway rule matches the address it names directly`() {
        // A gateway:-prefixed rule compares the address (the gateway's own IP)
        // against the target after the prefix — exact or CIDR.
        assertTrue(NetworkMatcher.matches("192.168.1.1", "gateway:192.168.1.1"))
        assertTrue(NetworkMatcher.matches("192.168.1.1", "gateway:192.168.1.0/24"))
        assertFalse(NetworkMatcher.matches("10.0.0.1", "gateway:192.168.1.0/24"))
    }

    @Test
    fun `shouldStop only routes gateway rules to gateway addresses`() {
        // An interface address equal to a gateway target must not satisfy a
        // gateway: rule through the address path (Bettbox's separation).
        val rules = "gateway:192.168.1.1"
        assertFalse(NetworkMatcher.shouldStop(ips = listOf("192.168.1.1"), gateways = emptyList(), rules = rules))
        assertTrue(NetworkMatcher.shouldStop(ips = emptyList(), gateways = listOf("192.168.1.1"), rules = rules))
    }

    // --- shouldStop ------------------------------------------------------------

    @Test
    fun `shouldStop via interface address`() {
        assertTrue(
            NetworkMatcher.shouldStop(
                ips = listOf("192.168.1.23"),
                gateways = emptyList(),
                rules = "192.168.0.0/16, gateway:10.0.0.1",
            ),
        )
    }

    @Test
    fun `shouldStop via gateway`() {
        assertTrue(
            NetworkMatcher.shouldStop(
                ips = listOf("172.30.5.5"),
                gateways = listOf("192.168.1.1"),
                rules = "gateway:192.168.1.1",
            ),
        )
    }

    @Test
    fun `shouldStop false when nothing matches`() {
        assertFalse(
            NetworkMatcher.shouldStop(
                ips = listOf("172.30.5.5"),
                gateways = listOf("10.9.9.9"),
                rules = "192.168.0.0/16, gateway:192.168.1.1",
            ),
        )
    }

    @Test
    fun `shouldStop false on empty inputs`() {
        assertFalse(NetworkMatcher.shouldStop(emptyList(), emptyList(), "0.0.0.0/0"))
        assertFalse(NetworkMatcher.shouldStop(listOf("1.2.3.4"), emptyList(), ""))
    }

    // --- networkKey -------------------------------------------------------------

    @Test
    fun `networkKey is order- and duplicate-insensitive`() {
        assertEquals(
            NetworkMatcher.networkKey(listOf("10.0.0.2", "10.0.0.1")),
            NetworkMatcher.networkKey(listOf("10.0.0.1", "10.0.0.2")),
        )
        assertEquals(
            NetworkMatcher.networkKey(listOf("10.0.0.1", "10.0.0.1")),
            NetworkMatcher.networkKey(listOf("10.0.0.1")),
        )
        assertEquals("", NetworkMatcher.networkKey(emptyList()))
    }
}
