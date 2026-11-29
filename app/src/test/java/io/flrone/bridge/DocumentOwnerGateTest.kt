package io.flrone.bridge

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The document-owner gate is a process-wide singleton, so every test restores
 * the fail-closed default in [restore] — a leaked lambda would let an
 * unrelated test's document write past a gate that production installs only
 * once the service engine is up.
 */
class DocumentOwnerGateTest {

    @After
    fun restore() {
        DocumentOwnerGate.ensure = { false }
    }

    @Test
    fun `an unregistered gate refuses the write`() {
        // The field default: no owner has registered, so a write must be refused.
        assertFalse(runBlockingGate())
    }

    @Test
    fun `a registered gate answers from its own check`() {
        DocumentOwnerGate.ensure = { true }
        assertTrue(runBlockingGate())
        DocumentOwnerGate.ensure = { false }
        assertFalse(runBlockingGate())
    }

    @Test
    fun `restoring the default closes the gate again`() {
        DocumentOwnerGate.ensure = { true }
        assertTrue(runBlockingGate())
        restore()
        assertFalse(runBlockingGate())
    }

    /** [DocumentOwnerGate.beforeWrite] is suspending; drive it from a coroutine. */
    private fun runBlockingGate(): Boolean = runBlocking {
        DocumentOwnerGate.beforeWrite()
    }
}
