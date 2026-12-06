package io.flrone.bridge

import io.flrone.testing.TestSeams
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.ProxyGroup
import io.nekohasekai.sagernet.database.SubUserInfo
import io.nekohasekai.sagernet.database.SubscriptionOptions
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The Kotlin -> Dart write surface (ADR 0005 final stage). Every catalog write
 * maps an entity back to the exact Room column names Dart stores, so a row
 * written here reads back identically through DartProfileStore. A drift in
 * these mappers is silent data corruption on the next config build — pin every
 * nullable and sentinel column here.
 */
class DartProfileWriterTest {

    @get:Rule
    val seams = TestSeams()

    @Test
    fun `profile row carries every column present on the entity`() {
        val profile = ProxyEntity(
            id = 7L,
            type = "vless",
            name = "node-7",
            groupId = 3L,
            userOrder = 2L,
            latency = 120,
            latencyAt = 1700000000L,
            dlSpeed = "12Mbps",
            ulSpeed = null,
            testCountry = "US",
            ipOut = "1.2.3.4",
            outboundJson = "{\"type\":\"vless\"}",
            rx = 100L,
            tx = 200L,
            testError = null,
        )
        val row = DartProfileWriter.profileRow(profile)
        assertEquals(7L, row["id"])
        assertEquals("vless", row["type"])
        assertEquals("node-7", row["name"])
        assertEquals(3L, row["gid"])
        assertEquals(2L, row["user_order"])
        assertEquals(120, row["latency"])
        assertEquals(1700000000L, row["latency_at"])
        assertEquals("12Mbps", row["dl_speed"])
        assertEquals(null, row["ul_speed"])
        assertEquals("US", row["test_country"])
        assertEquals("1.2.3.4", row["ip_out"])
        assertEquals("{\"type\":\"vless\"}", row["outbound_json"])
        assertEquals(100L, row["traffic_dl"])
        assertEquals(200L, row["traffic_up"])
        assertEquals(null, row["test_error"])
        // The mapper must emit the Room column set exactly, no more and no less.
        assertEquals(15, row.size)
        assertTrue(row.containsKey("traffic_dl"))
    }

    @Test
    fun `group row carries both opaque codecs as text and the -1 sentinels`() {
        val group = ProxyGroup(
            id = 4L,
            archive = true,
            skipAutoUpdate = true,
            name = "sub",
            url = "https://example.test/sub",
            info = "",
            subLastUpdate = 42L,
            frontProxyId = -1L,
            landingProxyId = 9L,
            columnWidthJson = "{\"a\":1}",
            scrollLastProfile = -1,
            autoClearUnavailable = true,
            testSortBy = 1,
            trafficSortBy = 2,
            testItemsToShow = 3,
            typeSortBy = 1,
            subOptions = SubscriptionOptions().apply { updateInterval = 60 },
            subMetadata = SubUserInfo(),
            sortMethod = 2,
            sortDescending = true,
            displayOrder = 5L,
            routeId = -1L,
            importSubRoute = true,
        )
        val row = DartProfileWriter.groupRow(group)
        assertEquals(4L, row["id"])
        assertEquals(true, row["archive"])
        assertEquals(true, row["skip_auto_update"])
        assertEquals("sub", row["name"])
        assertEquals("https://example.test/sub", row["url"])
        assertEquals(42L, row["sub_last_update"])
        assertEquals(-1L, row["front_proxy_id"])
        assertEquals(9L, row["landing_proxy_id"])
        assertEquals(-1, row["scroll_last_profile"])
        assertEquals(-1L, row["route_id"])
        assertEquals(true, row["import_sub_route"])
        assertTrue((row["sub_options_json"] as String).contains("60"))
        assertTrue(row["sub_metadata_json"] is String)
        assertEquals(23, row.size)
    }

    @Test
    fun `without an owner a typed mutation fails closed and restores the entity ids`() {
        // A JVM test never attaches a Flutter messenger; the writer must throw
        // ProfilesDocumentOwnerUnavailable so a typed write can never silently
        // vanish (the entity would stay in memory only while the document looks
        // unchanged). The pre-write id rewrite must be restored.
        DartProfileWriter.detach()
        DartProfileWriter.testTransport = null
        assertFalse(DartProfileWriter.attached())
        val p = ProxyEntity(id = 1L, type = "socks", groupId = 1L)
        val error = assertFails {
            runBlocking {
                DartProfileWriter.addProfiles(listOf(p), 1L)
            }
        }
        assertTrue(
            "the failure must be the typed owner error, got: $error",
            error is ProfilesDocumentOwnerUnavailable,
        )
        assertEquals(1L, p.id) // restored: no temporary negative id leaked
        assertEquals(1L, p.groupId)
    }

    @Test
    fun `applyDocument with an owner attached returns the ack`() {
        DartProfileWriter.detach()
        DartProfileWriter.testTransport = { method, args ->
            assertEquals("applyDocument", method)
            @Suppress("UNCHECKED_CAST")
            assertTrue((args as Map<String, Any?>).containsKey("profiles"))
            mapOf(
                "nextProfileId" to 12L,
                "nextGroupId" to 10L,
                "profileIds" to mapOf("-1" to 11L),
                "groupIds" to emptyMap<String, Long>(),
            )
        }
        val ack = runBlocking {
            DartProfileWriter.applyDocument(
                profiles = listOf(mapOf("id" to -1L, "type" to "socks")),
                allocateIds = true,
            )
        }
        assertEquals(12L, ack.nextProfileId)
        assertEquals(10L, ack.nextGroupId)
        assertEquals(mapOf(-1L to 11L), ack.profileIds)
    }

    @Test
    fun `a non-map ack from the owner fails closed`() {
        // Dart's applyDocument always acks the id map; a null (or Boolean)
        // reply is a broken owner, never a success.
        DartProfileWriter.detach()
        DartProfileWriter.testTransport = { _, _ -> null }
        val error = assertFails {
            runBlocking { DartProfileWriter.applyDocument(profiles = listOf(mapOf("id" to 1L))) }
        }
        assertTrue(error is ProfilesDocumentOwnerUnavailable)
    }

    @Test
    fun `a structural relay with no owner fails loudly instead of silently null`() {
        DartProfileWriter.detach()
        DartProfileWriter.testTransport = null
        runBlocking {
            try {
                DartProfileWriter.relay("configurationWrite", mapOf("id" to 1L))
                org.junit.Assert.fail("a structural write with no owner must throw")
            } catch (expected: ProfilesDocumentOwnerUnavailable) {
                assertTrue(expected.message!!.contains("owner is unavailable"))
            }
        }
    }

    @Test
    fun `an election race resolves when the owner attaches inside the wait window`() {
        // The service engine's channel is installed a moment after the Kotlin
        // attach; a boot write racing that window must wait (bounded) and land
        // on the elected owner instead of failing. The transport appears
        // shortly after the write starts, mirroring the attach race.
        DartProfileWriter.detach()
        DartProfileWriter.testTransport = null
        DartProfileWriter.ownerElectionTimeoutMs = 2_000L
        runBlocking {
            val ack = coroutineScope {
                val write = async {
                    DartProfileWriter.applyDocument(profiles = listOf(mapOf("id" to 1L)))
                }
                // The write's first ensureOwner() miss (testTransport is checked
                // before the channel in callOwner, so simulate the attach landing
                // while the election wait is polling).
                delay(50)
                DartProfileWriter.testTransport = { _, _ ->
                    mapOf("nextProfileId" to 5L, "nextGroupId" to 5L)
                }
                write.await()
            }
            assertEquals(5L, ack.nextProfileId)
        }
    }

    @Test
    fun `a genuinely absent owner is reported after the bounded election window`() {
        DartProfileWriter.detach()
        DartProfileWriter.testTransport = null
        // Short window: the test proves the bounded wait runs out and reports
        // the typed error, not an immediate throw and not an unbounded park.
        DartProfileWriter.ownerElectionTimeoutMs = 120L
        val began = System.currentTimeMillis()
        val error = assertFails {
            runBlocking {
                DartProfileWriter.applyDocument(profiles = listOf(mapOf("id" to 1L)))
            }
        }
        assertTrue(error is ProfilesDocumentOwnerUnavailable)
        assertTrue(error.message!!.contains("applyDocument"))
        val waited = System.currentTimeMillis() - began
        assertTrue("the election window must actually run (waited ${waited}ms)", waited >= 100)
        assertTrue("the wait must stay bounded (waited ${waited}ms)", waited < 5_000)
    }

    @Test
    fun `applyDocument payload keeps every declared key`() {
        // The row-mapping payload is the wire contract with Dart's
        // AppliedProfilesDocument.parse; a dropped key is silent corruption.
        var seenMethod = ""
        var seenArgs: Map<String, Any?> = emptyMap()
        DartProfileWriter.testTransport = { method, args ->
            seenMethod = method
            @Suppress("UNCHECKED_CAST")
            seenArgs = args as Map<String, Any?>
            mapOf("nextProfileId" to 1L, "nextGroupId" to 1L)
        }
        val group = ProxyGroup(id = 4L, name = "sub", url = "https://example.test/sub")
        runBlocking {
            DartProfileWriter.applyDocument(
                profiles = listOf(DartProfileWriter.profileRow(
                    ProxyEntity(id = 1L, type = "socks", groupId = 4L),
                )),
                groups = listOf(DartProfileWriter.groupRow(group)),
                replaceAll = true,
                nextProfileId = 10L,
                nextGroupId = 10L,
                deleteProfileIds = listOf(2L),
                deleteGroupIds = listOf(3L),
                profilePatches = mapOf(1L to mapOf("latency" to 5)),
                allocateIds = true,
                reorderGroupId = 4L,
                reorderProfileIds = listOf(1L),
                reorderGroups = true,
                trafficDeltas = mapOf(1L to Pair(7L, 9L)),
            )
        }
        assertEquals("applyDocument", seenMethod)
        for (key in listOf(
            "replaceAll", "profiles", "groups", "deleteProfileIds",
            "deleteGroupIds", "allocateIds", "profilePatches",
            "reorderGroupId", "reorderProfileIds", "reorderGroups",
            "trafficDeltas", "nextProfileId", "nextGroupId",
        )) {
            assertTrue("applyDocument payload lost $key", seenArgs.containsKey(key))
        }
    }

    // --- KB-10: the envelope id is allocated atomically -----------------------

    @Test
    fun `envelope ids stay unique across concurrent writers`() {
        // The writers run on several IO workers; a @Volatile var + `++` loses
        // increments there, so two envelopes could carry the same id.
        val writers = 8
        val perWriter = 500
        val ids = ConcurrentHashMap.newKeySet<Int>()
        val start = CountDownLatch(1)
        val done = CountDownLatch(writers)
        repeat(writers) { index ->
            Thread({
                start.await()
                repeat(perWriter) { ids.add(DartProfileWriter.nextEnvelopeId()) }
                done.countDown()
            }, "profile-writer-$index").start()
        }
        start.countDown()
        assertTrue("the writers did not finish", done.await(20, TimeUnit.SECONDS))
        assertEquals(writers * perWriter, ids.size)
    }

    /** Detach the engine state; the process-wide seam values are restored by [seams]. */
    @After
    fun restoreWriterState() {
        DartProfileWriter.detach()
    }

    /** runCatching swallows CancellationException too; use a plain catch. */
    private fun assertFails(block: () -> Unit): Throwable {
        try {
            block()
        } catch (e: Throwable) {
            return e
        }
        org.junit.Assert.fail("the block must throw")
        throw IllegalStateException("unreachable")
    }
}
