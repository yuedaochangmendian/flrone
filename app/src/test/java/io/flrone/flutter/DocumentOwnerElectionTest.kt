package io.flrone.flutter

import io.flrone.bridge.DartProfileWriter
import io.flrone.bridge.ProfilesDocumentOwnerUnavailable
import io.flrone.bridge.ReplyGate
import io.flutter.plugin.common.BinaryMessenger
import kotlinx.coroutines.runBlocking
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.After
import org.junit.Before
import org.junit.Test

/**
 * The owner election, single-engine phase 2. The UI engine is the **primary**
 * owner of `documents/profiles.json` (its bridge elects itself with
 * [DartProfileWriter.attachUi] at attach); the dormant service engine is a
 * fallback whose attach is refused while a UI owner is live. The tests use a
 * fake [BinaryMessenger] (only identity matters — no channel call is made
 * while the writer merely attaches/detaches).
 */
class DocumentOwnerElectionTest {

    private val serviceMessenger = FakeMessenger("service")
    private val uiMessenger = FakeMessenger("ui")

    @Before
    fun setUp() {
        DartProfileWriter.testTransport = null
        DartProfileWriter.detach()
        DartProfileWriter.clearUiMessenger()
        DartProfileWriter.registerUiMessenger(uiMessenger)
        ServiceEngineManager.ensureForDocument = null
        ServiceEngineManager.ownerAttachTimeoutMs = 50L
    }

    @After
    fun tearDown() {
        DartProfileWriter.testTransport = null
        DartProfileWriter.detach()
        DartProfileWriter.clearUiMessenger()
        ServiceEngineManager.ensureForDocument = null
        ServiceEngineManager.ownerAttachTimeoutMs = 2_000L
    }

    @Test
    fun `attachUi elects the UI engine as the primary owner`() {
        assertTrue(DartProfileWriter.attachUi())
        assertEquals(DartProfileWriter.OwnerRole.UI, DartProfileWriter.currentRole())
        assertTrue(DartProfileWriter.attached())
    }

    @Test
    fun `the service fallback is refused while a UI owner is attached`() {
        assertTrue(DartProfileWriter.attachUi())
        // The dormant fallback engine must never steal ownership from the
        // live UI: the single-writer rule beats engine seniority.
        assertFalse(DartProfileWriter.attachService(serviceMessenger))
        assertEquals(DartProfileWriter.OwnerRole.UI, DartProfileWriter.currentRole())
        assertTrue(DartProfileWriter.attached())
    }

    @Test
    fun `a UI attach drains and replaces a service fallback`() {
        // The service fallback owns first (the engine-only boot window, a
        // tile/boot start before the UI ever came up); the arriving UI must
        // replace it, not coexist with it.
        assertTrue(DartProfileWriter.attachService(serviceMessenger))
        assertEquals(DartProfileWriter.OwnerRole.SERVICE, DartProfileWriter.currentRole())
        assertTrue(DartProfileWriter.attachUi())
        assertEquals(DartProfileWriter.OwnerRole.UI, DartProfileWriter.currentRole())
    }

    @Test
    fun `attachService keeps a service owner on a repeat call`() {
        assertTrue(DartProfileWriter.attachService(serviceMessenger))
        // Idempotent: a second attach of the same role is a no-op, not a drain.
        assertTrue(DartProfileWriter.attachService(serviceMessenger))
        assertEquals(DartProfileWriter.OwnerRole.SERVICE, DartProfileWriter.currentRole())
    }

    @Test
    fun `detach(UI) leaves ownership NONE and a later write fails closed`() {
        assertTrue(DartProfileWriter.attachUi())
        DartProfileWriter.detach(DartProfileWriter.OwnerRole.UI)
        assertEquals(DartProfileWriter.OwnerRole.NONE, DartProfileWriter.currentRole())
        assertFalse(DartProfileWriter.attached())
        // Fail closed: with the UI closed and no fallback engine, a structural
        // write is reported, never silently dropped.
        DartProfileWriter.ownerElectionTimeoutMs = 100L
        val error = runCatching {
            runBlocking {
                DartProfileWriter.applyDocument(profiles = listOf(mapOf("id" to 1L)))
            }
        }.exceptionOrNull()
        assertTrue(
            "the failure must be the typed owner error, got: $error",
            error is ProfilesDocumentOwnerUnavailable,
        )
    }

    @Test
    fun `detaching only the named role leaves the other untouched`() {
        assertTrue(DartProfileWriter.attachUi())
        // A service detach while the UI owns must be a no-op.
        DartProfileWriter.detach(DartProfileWriter.OwnerRole.SERVICE)
        assertEquals(DartProfileWriter.OwnerRole.UI, DartProfileWriter.currentRole())
        assertTrue(DartProfileWriter.attached())
    }

    @Test
    fun `a write through the elected UI owner reaches its transport and answers the ack`() =
        runBlocking {
            assertTrue(DartProfileWriter.attachUi())
            DartProfileWriter.testTransport = { method, args ->
                assertEquals("applyDocument", method)
                @Suppress("UNCHECKED_CAST")
                assertTrue((args as Map<String, Any?>).containsKey("allocateIds"))
                mapOf(
                    "nextProfileId" to 3L,
                    "nextGroupId" to 2L,
                    "profileIds" to mapOf("-1" to 2L),
                    "groupIds" to mapOf("-2" to 1L),
                )
            }
            val ack = DartProfileWriter.applyDocument(
                profiles = listOf(mapOf("id" to -1L)),
                allocateIds = true,
            )
            assertEquals(3L, ack.nextProfileId)
            assertEquals(2L, ack.profileIds[-1L])
            assertEquals(1L, ack.groupIds[-2L])
        }

    @Test
    fun `attachUi without a registered messenger is refused`() {
        DartProfileWriter.clearUiMessenger()
        assertFalse(DartProfileWriter.attachUi())
        assertEquals(DartProfileWriter.OwnerRole.NONE, DartProfileWriter.currentRole())
    }

    @Test
    fun `ensureDocumentOwner answers true for a live UI owner without the fallback engine`() =
        runBlocking {
            assertTrue(DartProfileWriter.attachUi())
            var ensureCalls = 0
            ServiceEngineManager.ensureForDocument = {
                ensureCalls++
                false
            }
            assertTrue(ServiceEngineManager.ensureDocumentOwner())
            assertEquals(
                "the live UI owner must short-circuit the fallback engine bring-up",
                0,
                ensureCalls,
            )
            assertEquals(DartProfileWriter.OwnerRole.UI, DartProfileWriter.currentRole())
        }

    @Test
    fun `ensureDocumentOwner brings up the fallback engine only when nothing owns`() =
        runBlocking {
            assertEquals(DartProfileWriter.OwnerRole.NONE, DartProfileWriter.currentRole())
            var ensureCalls = 0
            ServiceEngineManager.ensureForDocument = {
                ensureCalls++
                // The fallback engine attaches only when no UI owner exists;
                // its attachService must succeed here.
                assertTrue(DartProfileWriter.attachService(serviceMessenger))
                true
            }
            assertTrue(ServiceEngineManager.ensureDocumentOwner())
            assertEquals(1, ensureCalls)
            assertEquals(DartProfileWriter.OwnerRole.SERVICE, DartProfileWriter.currentRole())
        }

    @Test
    fun `a reply gate settles exactly once`() {
        val gate = ReplyGate()
        assertTrue(gate.claim())
        assertFalse(gate.claim())
    }

    private class FakeMessenger(private val name: String) : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) {}
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
        override fun toString(): String = "FakeMessenger($name)"
    }
}
